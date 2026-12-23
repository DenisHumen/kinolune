// SPDX-License-Identifier: MPL-2.0
//! Per-node logs, version vectors and anti-entropy (SYNC-017, ADR-0157 §1–2).
//!
//! Every node (server, desktop hub, phone, a journal in a shared folder)
//! writes its ops into its own append-only log:
//!
//! - `seq` goes 1, 2, 3, … without holes. It is a counter, not a time, so
//!   completeness of delivery never depends on clocks.
//! - Each [`Entry`] names the hash of the previous entry of the same origin
//!   (`prev`, [`GENESIS`] for `seq` 1) and carries its own hash: a damaged
//!   entry is seen at once, a hole by the next `seq`.
//! - Ops of other origins are kept in their origin's log unchanged and
//!   passed on as they are.
//!
//! A node knows its [`VersionVector`] `{origin: last seq it holds without
//! holes}`. Two nodes exchange vectors (`hello.vv`, `vv`) and each sends the
//! other the ranges it lacks ([`NodeLog::missing_for`]) in any order and in
//! batches; an entry that arrives early waits ([`Inserted::Gap`]) until the
//! hole before it is filled, from this peer or any other (`want`). A damaged
//! entry ([`Inserted::Corrupt`]) is not stored and is asked for again.
//!
//! The [`Digest`] of the materialised state (a hash tree by partition:
//! data kind, profile, key bucket) catches what vectors cannot: an op that
//! was stored but applied wrongly, or an op that reached a node outside the
//! logs (an older peer). Nodes compare digests every
//! [`DIGEST_INTERVAL_MS`] and after a long break; the ops of differing
//! partitions are applied again and sent to the peer.
//!
//! Once every member of the cluster holds a prefix of a log (causal
//! stability, [`crate::cluster`]), [`NodeLog::compact`] folds it into a
//! base: only the entry that won each register is kept, tombstones go after
//! a second round of acks, and a node that is too far behind goes on from
//! the base ([`BaseFrame`], SYNC-019, ADR-0157 §5–6).
//!
//! The module is sans-IO and in memory; the server hub persists the same
//! entries in SQLite, the shared folder in its journal lines.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};

use crate::Error;
use crate::hlc::is_valid_device_id;
use crate::op::{Op, OpId};
use crate::proto::{ENC_PLAIN, Message, OpFrame, Payload};
use crate::state::Stamp;

/// `prev` of the first entry of a log.
pub const GENESIS: &str = "0000000000000000000000000000000000000000000000000000000000000000";
/// Length of a hash in hex characters.
pub const HASH_LEN: usize = 64;
/// Most entries of one origin kept out of order, waiting for a hole.
pub const MAX_PENDING: usize = 10_000;
/// Most origins in a vector on the wire.
pub const MAX_VECTOR_LEN: usize = 4_096;
/// Version of the [`Digest`] layout; digests of other versions are not
/// compared.
pub const DIGEST_VERSION: u32 = 1;
/// Most partitions in a digest on the wire.
pub const MAX_DIGEST_PARTS: usize = 8_192;
/// Key buckets per `(kind, profile)` partition.
pub const BUCKETS: u8 = 16;
/// How often nodes compare digests (ADR-0157 §2: every 10 minutes).
pub const DIGEST_INTERVAL_MS: u64 = 10 * 60 * 1000;

/// Prefix of the log ids of one run of an app: its log lives in memory and
/// ends with the run ([`is_run_log`]).
const RUN_PREFIX: &str = "run-";

/// A log id for a run of an app that starts now (SYNC-024).
pub fn new_run_log() -> String {
    format!("{RUN_PREFIX}{}", uuid::Uuid::now_v7())
}

/// Whether `origin` is the log of one run of an app. A server that gets
/// such an op from a device writes it into its own log instead: otherwise
/// every start of every app would stay in the vectors for good.
pub fn is_run_log(origin: &str) -> bool {
    origin.starts_with(RUN_PREFIX)
}

const DOMAIN: &[u8] = b"kinolune.log.v1\0";

fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write as _;
    let mut s = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        let _ = write!(s, "{b:02x}");
    }
    s
}

/// Whether `s` looks like a hash: 64 lowercase hex characters.
pub fn is_hash(s: &str) -> bool {
    s.len() == HASH_LEN && s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// Hash of an entry: SHA-256 over the origin, `seq`, `prev`, `op_id` and the
/// payload exactly as stored (an opaque payload is hashed unread).
pub fn entry_hash(origin: &str, seq: u64, prev: &str, op_id: OpId, payload: &Payload) -> String {
    let mut h = Sha256::new();
    h.update(DOMAIN);
    h.update(origin.as_bytes());
    h.update([0]);
    h.update(seq.to_be_bytes());
    h.update(prev.as_bytes());
    h.update([0]);
    h.update(op_id.to_string().as_bytes());
    h.update([0]);
    h.update(payload.enc.as_bytes());
    h.update([0]);
    h.update(payload.body.as_bytes());
    hex(&h.finalize())
}

/// Where an op sits in its origin's log. Travels in `op` frames from
/// protocol 2 on; older peers ignore it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LogMeta {
    /// Node whose log holds the op.
    pub origin: String,
    /// Position in that log, from 1 without holes.
    pub oseq: u64,
    /// Hash of the previous entry of the origin ([`GENESIS`] for 1).
    pub prev: String,
    /// Hash of this entry ([`entry_hash`]).
    pub hash: String,
}

impl LogMeta {
    /// Checks ids and hash formats.
    pub fn validate(&self) -> Result<(), Error> {
        if !is_valid_device_id(&self.origin) {
            return Err(Error::Invalid("origin"));
        }
        if self.oseq == 0 || !is_hash(&self.prev) || !is_hash(&self.hash) {
            return Err(Error::Invalid("log entry"));
        }
        Ok(())
    }
}

/// One entry of a node log.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub origin: String,
    pub seq: u64,
    pub prev: String,
    pub op_id: OpId,
    pub payload: Payload,
}

impl Entry {
    /// Its hash ([`entry_hash`]).
    pub fn hash(&self) -> String {
        entry_hash(
            &self.origin,
            self.seq,
            &self.prev,
            self.op_id,
            &self.payload,
        )
    }

    /// The `op` frame that carries it.
    pub fn frame(&self) -> OpFrame {
        OpFrame {
            op_id: self.op_id,
            seq: None,
            payload: self.payload.clone(),
            log: Some(LogMeta {
                origin: self.origin.clone(),
                oseq: self.seq,
                prev: self.prev.clone(),
                hash: self.hash(),
            }),
        }
    }

    /// The entry of a frame and the hash the frame claims for it; `None`
    /// for a frame without log position (an older peer, or an op of the
    /// app that is not logged yet).
    pub fn from_frame(frame: &OpFrame) -> Option<(Self, String)> {
        let meta = frame.log.as_ref()?;
        Some((
            Self {
                origin: meta.origin.clone(),
                seq: meta.oseq,
                prev: meta.prev.clone(),
                op_id: frame.op_id,
                payload: frame.payload.clone(),
            },
            meta.hash.clone(),
        ))
    }

    /// The op inside, if this build reads it.
    pub fn open(&self) -> Option<Op> {
        if self.payload.enc != ENC_PLAIN {
            return None;
        }
        crate::outbox::decode(&self.payload.body)
            .ok()
            .filter(|op| op.op_id == self.op_id)
    }
}

/// A range of one origin's log, both ends included.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Range {
    pub origin: String,
    pub from: u64,
    pub to: u64,
}

impl Range {
    /// Checks the origin and the bounds.
    pub fn validate(&self) -> Result<(), Error> {
        if !is_valid_device_id(&self.origin) {
            return Err(Error::Invalid("origin"));
        }
        if self.from == 0 || self.from > self.to {
            return Err(Error::Invalid("range"));
        }
        Ok(())
    }
}

/// `{origin: last seq held without holes}`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct VersionVector(pub BTreeMap<String, u64>);

impl VersionVector {
    /// The `seq` held of `origin` (0: nothing).
    pub fn get(&self, origin: &str) -> u64 {
        self.0.get(origin).copied().unwrap_or(0)
    }

    /// Raises `origin` to at least `seq`.
    pub fn raise(&mut self, origin: &str, seq: u64) {
        if seq > self.get(origin) {
            self.0.insert(origin.to_owned(), seq);
        }
    }

    /// Whether this vector holds everything `other` holds.
    pub fn covers(&self, other: &Self) -> bool {
        other.0.iter().all(|(o, s)| self.get(o) >= *s)
    }

    /// The ranges `other` holds and this vector does not.
    pub fn lacks(&self, other: &Self) -> Vec<Range> {
        other
            .0
            .iter()
            .filter(|(o, s)| self.get(o) < **s)
            .map(|(o, s)| Range {
                origin: o.clone(),
                from: self.get(o) + 1,
                to: *s,
            })
            .collect()
    }

    /// This vector cut to [`MAX_VECTOR_LEN`], the longest logs first: a
    /// longer one is refused by the peer together with its `hello`. What is
    /// left out only looks as if it was not held, so it is sent again and
    /// not compacted.
    pub fn fit(self) -> Self {
        if self.0.len() <= MAX_VECTOR_LEN {
            return self;
        }
        let mut all: Vec<(String, u64)> = self.0.into_iter().collect();
        all.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| b.0.cmp(&a.0)));
        all.truncate(MAX_VECTOR_LEN);
        Self(all.into_iter().collect())
    }

    /// Checks size and ids.
    pub fn validate(&self) -> Result<(), Error> {
        if self.0.len() > MAX_VECTOR_LEN {
            return Err(Error::Invalid("version vector size"));
        }
        if self.0.keys().all(|o| is_valid_device_id(o)) {
            Ok(())
        } else {
            Err(Error::Invalid("origin"))
        }
    }
}

/// What [`NodeLog::insert`] did with an entry.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Inserted {
    /// Stored. `ready` are the entries that joined the gapless part of
    /// their log now, in `seq` order: this one and the ones that waited
    /// behind it.
    New { ready: Vec<Entry> },
    /// Stored out of order; `missing` is the hole before it.
    Gap { missing: Range },
    /// Already held.
    Duplicate,
    /// The entry does not match its hash: not stored. Ask for `want` again,
    /// from this peer or any other.
    Corrupt { want: Range },
    /// The entry is intact but does not follow the log held here (another
    /// entry at the same `seq`, or `prev` is not the hash before it): the
    /// origin forked its log. Not stored; the held log wins.
    Conflict { at: Range },
    /// Not stored: too many entries wait for a hole, or the origin id is
    /// not valid.
    Dropped,
}

#[derive(Debug, Clone, Default)]
struct OriginLog {
    /// Entries and their hashes by `seq`: `base+1..=contiguous` and waiting
    /// ones.
    entries: BTreeMap<u64, (Entry, String)>,
    contiguous: u64,
    /// Entries `1..=base` were compacted ([`NodeLog::compact`]).
    base: u64,
    /// Hash of entry `base` (`None` while `base` is 0).
    base_hash: Option<String>,
}

impl OriginLog {
    fn from_head(head: &Head) -> Self {
        Self {
            entries: BTreeMap::new(),
            contiguous: head.seq,
            base: head.seq,
            base_hash: Some(head.hash.clone()),
        }
    }

    fn head(&self) -> &str {
        match self.entries.get(&self.contiguous) {
            Some((_, h)) => h,
            None => self.base_hash.as_deref().unwrap_or(GENESIS),
        }
    }

    /// Entries that waited behind the hole join, while their chain holds.
    fn join_waiting(&mut self) -> Vec<Entry> {
        let mut ready = Vec::new();
        loop {
            let next = self.contiguous + 1;
            let Some((e, _)) = self.entries.get(&next) else {
                break;
            };
            if e.prev != self.head() {
                // A forked entry waited there: drop it and everything after
                // it that waited, they are fetched again.
                let cut = self.contiguous;
                self.entries.retain(|s, _| *s <= cut);
                break;
            }
            ready.push(e.clone());
            self.contiguous = next;
        }
        ready
    }

    fn pending(&self) -> usize {
        let held = usize::try_from(self.contiguous - self.base).unwrap_or(usize::MAX);
        self.entries.len().saturating_sub(held)
    }
}

/// The last compacted entry of an origin: where its log goes on.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Head {
    pub seq: u64,
    pub hash: String,
}

/// What [`NodeLog::compact`] did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Compacted {
    /// Log entries folded into the base.
    pub folded: usize,
    /// Tombstones dropped for good, with the register they held. The
    /// caller forgets them in its state ([`crate::SyncState::forget`]).
    pub tombstones: Vec<(String, OpId)>,
    /// Ops no log holds any more: superseded ones and the tombstones. A
    /// hub drops them from its journal.
    pub gone: BTreeSet<OpId>,
    /// Time of the newest dropped tombstone, 0 if none: a later change of
    /// this node must be stamped after it even if the clock went back,
    /// for a member that still holds the tombstone (SYNC-020).
    pub forgotten_ms: u64,
}

/// When tombstones were first seen stable and what the cluster held then.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Round {
    /// Pointwise maximum of the members' vectors.
    pub frontier: VersionVector,
    /// Cluster time, ms.
    pub at_ms: u64,
}

/// A device counts as having seen a tombstone when it synced this long
/// after the tombstone was stable (it may have crashed right after it
/// received the op).
pub const DEVICE_MARGIN_MS: u64 = 24 * 60 * 60 * 1000;

/// Most origins in one [`BaseFrame`]: it stays well under
/// [`crate::proto::MAX_FRAME_LEN`].
pub const MAX_BASE_HEADS: usize = 1_000;

/// `base` (SYNC-019): the sender compacted its logs and the receiver lacks
/// entries that are gone. First come the frames with `heads`, then the
/// entries that won the compacted registers as ordinary `op` frames, then a
/// frame with `done`: now the receiver holds everything up to `heads` that
/// still means something and goes on from there ([`NodeLog::adopt`]).
///
/// A build that does not know the frame ignores it and still gets the ops.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct BaseFrame {
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub heads: BTreeMap<String, Head>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub done: bool,
}

impl BaseFrame {
    /// Checks ids, hashes and the size.
    pub fn validate(&self) -> Result<(), Error> {
        let ok = self.heads.len() <= MAX_BASE_HEADS
            && self
                .heads
                .iter()
                .all(|(o, h)| is_valid_device_id(o) && h.seq > 0 && is_hash(&h.hash));
        ok.then_some(()).ok_or(Error::Invalid("base"))
    }
}

/// How often one connection gets the whole base again at most…
pub const BASE_AGAIN: Duration = Duration::from_secs(60 * 60);
/// …and how soon the second time; each next wait is twice as long.
pub const BASE_RETRY: Duration = Duration::from_secs(10);

/// A peer of an older build never takes the base, so its vector keeps
/// asking for it: it gets the base once per connection and then ever more
/// rarely, down to every [`BASE_AGAIN`]. A peer that could not store it (a
/// full disk) gets it again soon (SYNC-020).
#[derive(Debug, Clone, Default)]
pub struct BasePacer {
    sent: Option<Instant>,
    times: u32,
}

impl BasePacer {
    fn allows(&mut self, now: Instant) -> bool {
        let wait = BASE_RETRY
            .saturating_mul(1 << self.times.saturating_sub(1).min(16))
            .min(BASE_AGAIN);
        let ok = self
            .sent
            .is_none_or(|at| now.saturating_duration_since(at) >= wait);
        if ok {
            self.sent = Some(now);
            self.times = self.times.saturating_add(1);
        }
        ok
    }
}

/// What [`NodeLog::adopt`] changed.
#[derive(Debug, Clone, Default)]
pub struct Adopted {
    /// Ops held here that the peer compacted and does not have any more: a
    /// deletion of them went through the whole cluster and was forgotten
    /// while this node was away. The caller clears them.
    pub cleared: Vec<Op>,
    /// Ops no log holds any more ([`Compacted::gone`]).
    pub gone: BTreeSet<OpId>,
}

/// The receiving side of `base` frames on one connection.
#[derive(Debug, Clone, Default)]
pub struct Adoption {
    heads: BTreeMap<String, Head>,
    kept: Vec<Entry>,
    ops: HashSet<OpId>,
    /// An entry came damaged: the base is not taken, the next exchange of
    /// vectors starts over.
    broken: bool,
}

impl Adoption {
    /// Takes a frame; true when the sender is done and the base can be
    /// taken with [`NodeLog::adopt`].
    pub fn frame(&mut self, frame: &BaseFrame) -> bool {
        self.heads
            .extend(frame.heads.iter().map(|(o, h)| (o.clone(), h.clone())));
        frame.done
    }

    /// Whether `frame` is one of the entries below the announced base: it
    /// is applied like any op but has no place in the log yet.
    pub fn takes(&mut self, frame: &OpFrame) -> bool {
        let Some((entry, hash)) = Entry::from_frame(frame) else {
            return false;
        };
        if self
            .heads
            .get(&entry.origin)
            .is_none_or(|h| entry.seq > h.seq)
        {
            return false;
        }
        if entry.hash() != hash {
            self.broken = true;
            return false;
        }
        self.ops.insert(entry.op_id);
        self.kept.push(entry);
        true
    }

    /// An op of the base was not stored here: do not take the base.
    pub fn fail(&mut self) {
        self.broken = true;
    }
}

/// A compacted entry kept for its register, or because this build cannot
/// read it.
#[derive(Debug, Clone)]
struct Kept {
    entry: Entry,
    /// For a tombstone: the [`Round`] in which it was first seen stable;
    /// it is dropped once the frontier of that round is stable too.
    round: Option<u64>,
}

/// The entry that won a register: its stamp and its place.
#[derive(Debug, Clone)]
struct Winner {
    stamp: Stamp,
    origin: String,
    seq: u64,
}

/// The logs a node holds: its own and every other origin's.
#[derive(Debug, Clone)]
pub struct NodeLog {
    me: String,
    logs: BTreeMap<String, OriginLog>,
    /// Newest stamp per register among the readable stored entries: the
    /// state the logs materialise, for [`NodeLog::digest`].
    winners: HashMap<String, Winner>,
    /// Compacted entries that won their register, by register.
    kept: BTreeMap<String, Kept>,
    /// Compacted entries this build cannot read, by `(origin, seq)`.
    opaque: BTreeMap<(String, u64), Entry>,
    /// Rounds that kept tombstones wait for.
    rounds: BTreeMap<u64, Round>,
    /// Only in an app ([`is_run_log`]): where servers wrote the ops, by op.
    places: HashMap<OpId, Vec<(String, u64)>>,
}

/// What a node stores of its compacted logs, to start again from.
#[derive(Debug, Clone, Default)]
pub struct Stored {
    pub heads: BTreeMap<String, Head>,
    /// Kept entries, each with its round.
    pub kept: Vec<(Entry, Option<u64>)>,
    pub rounds: BTreeMap<u64, Round>,
    /// The log above the heads.
    pub entries: Vec<Entry>,
}

impl NodeLog {
    /// An empty set of logs for node `me`.
    pub fn new(me: impl Into<String>) -> Result<Self, Error> {
        let me = me.into();
        if !is_valid_device_id(&me) {
            return Err(Error::Invalid("device id"));
        }
        Ok(Self {
            me,
            logs: BTreeMap::new(),
            winners: HashMap::new(),
            kept: BTreeMap::new(),
            opaque: BTreeMap::new(),
            rounds: BTreeMap::new(),
            places: HashMap::new(),
        })
    }

    /// Logs restored from stored entries (in any order). Returns the logs
    /// and how many entries were refused (damaged or forked); those are
    /// fetched again from peers.
    pub fn restore(
        me: impl Into<String>,
        entries: impl IntoIterator<Item = Entry>,
    ) -> Result<(Self, usize), Error> {
        Self::restore_compacted(
            me,
            Stored {
                entries: entries.into_iter().collect(),
                ..Stored::default()
            },
        )
    }

    /// [`NodeLog::restore`] of logs that were compacted.
    pub fn restore_compacted(
        me: impl Into<String>,
        stored: Stored,
    ) -> Result<(Self, usize), Error> {
        let mut log = Self::new(me)?;
        let mut refused = 0;
        for (origin, head) in stored.heads {
            if !is_valid_device_id(&origin) || head.seq == 0 || !is_hash(&head.hash) {
                refused += 1;
                continue;
            }
            log.logs.insert(origin, OriginLog::from_head(&head));
        }
        for (entry, round) in stored.kept {
            log.note_winner(&entry);
            log.keep_in(entry, round.filter(|r| stored.rounds.contains_key(r)));
        }
        log.rounds = stored.rounds;
        for e in stored.entries {
            let hash = e.hash();
            if matches!(
                log.insert(e, &hash),
                Inserted::Corrupt { .. } | Inserted::Conflict { .. } | Inserted::Dropped
            ) {
                refused += 1;
            }
        }
        Ok((log, refused))
    }

    /// Id of this node (origin of its own entries).
    pub fn me(&self) -> &str {
        &self.me
    }

    /// Appends an op of this node to its own log.
    pub fn append_local(&mut self, op_id: OpId, payload: Payload) -> Entry {
        let me = self.me.clone();
        let log = self.logs.entry(me.clone()).or_default();
        // Waiting entries of our own origin (a peer echoing a log we lost)
        // are dropped: this node writes its log, nobody else.
        let keep = log.contiguous;
        log.entries.retain(|s, _| *s <= keep);
        let entry = Entry {
            origin: me,
            seq: log.contiguous + 1,
            prev: log.head().to_owned(),
            op_id,
            payload,
        };
        let hash = entry.hash();
        log.entries.insert(entry.seq, (entry.clone(), hash));
        log.contiguous = entry.seq;
        self.note_winner(&entry);
        entry
    }

    /// [`append_local`](Self::append_local) of a frame's op.
    pub fn append_frame(&mut self, frame: &OpFrame) -> Entry {
        self.append_local(frame.op_id, frame.payload.clone())
    }

    fn note_winner(&mut self, entry: &Entry) {
        let Some(op) = entry.open() else { return };
        let stamp: Stamp = (op.hlc, op.op_id);
        let register = op.body.register();
        match self.winners.get(&register) {
            Some(kept) if kept.stamp >= stamp => {}
            _ => {
                self.winners.insert(
                    register,
                    Winner {
                        stamp,
                        origin: entry.origin.clone(),
                        seq: entry.seq,
                    },
                );
            }
        }
    }

    /// Stores an entry received with `hash` (the hash the sender claims).
    pub fn insert(&mut self, entry: Entry, hash: &str) -> Inserted {
        if !is_valid_device_id(&entry.origin) || entry.seq == 0 {
            return Inserted::Dropped;
        }
        let one = Range {
            origin: entry.origin.clone(),
            from: entry.seq,
            to: entry.seq,
        };
        let real = entry.hash();
        if real != hash {
            return Inserted::Corrupt { want: one };
        }
        if is_run_log(&self.me) && !is_run_log(&entry.origin) {
            let places = self.places.entry(entry.op_id).or_default();
            if !places.iter().any(|(o, _)| *o == entry.origin) {
                places.push((entry.origin.clone(), entry.seq));
            }
        }
        let log = self.logs.entry(entry.origin.clone()).or_default();
        if entry.seq <= log.base {
            // Compacted: every member held it.
            return Inserted::Duplicate;
        }
        if let Some((_, held)) = log.entries.get(&entry.seq) {
            return if *held == real {
                Inserted::Duplicate
            } else {
                Inserted::Conflict { at: one }
            };
        }
        if entry.seq > log.contiguous + 1 {
            if log.pending() >= MAX_PENDING {
                return Inserted::Dropped;
            }
            let missing = Range {
                origin: entry.origin.clone(),
                from: log.contiguous + 1,
                to: entry.seq - 1,
            };
            // The waiting entry right after it must point at it.
            if let Some((next, _)) = log.entries.get(&(entry.seq + 1))
                && next.prev != real
            {
                return Inserted::Conflict { at: one };
            }
            log.entries.insert(entry.seq, (entry.clone(), real));
            self.note_winner(&entry);
            return Inserted::Gap { missing };
        }
        // seq == contiguous + 1
        if entry.prev != log.head() {
            return Inserted::Conflict { at: one };
        }
        log.entries.insert(entry.seq, (entry, real));
        log.contiguous += 1;
        let mut ready = vec![log.entries[&log.contiguous].0.clone()];
        ready.extend(log.join_waiting());
        // The waiting ones were counted when they were stored.
        let first = ready[0].clone();
        self.note_winner(&first);
        Inserted::New { ready }
    }

    /// [`insert`](Self::insert) of a frame; `None` for a frame without log
    /// position.
    pub fn insert_frame(&mut self, frame: &OpFrame) -> Option<Inserted> {
        let (entry, hash) = Entry::from_frame(frame)?;
        Some(self.insert(entry, &hash))
    }

    /// The vector of this node.
    pub fn vector(&self) -> VersionVector {
        VersionVector(
            self.logs
                .iter()
                .filter(|(_, l)| l.contiguous > 0)
                .map(|(o, l)| (o.clone(), l.contiguous))
                .collect(),
        )
    }

    /// The `seq` held without holes of `origin`.
    pub fn contiguous(&self, origin: &str) -> u64 {
        self.logs.get(origin).map_or(0, |l| l.contiguous)
    }

    /// Where the log of `origin` was compacted (0: not at all).
    pub fn base(&self, origin: &str) -> u64 {
        self.logs.get(origin).map_or(0, |l| l.base)
    }

    /// The compaction bases of all origins.
    pub fn bases(&self) -> VersionVector {
        VersionVector(
            self.logs
                .iter()
                .filter(|(_, l)| l.base > 0)
                .map(|(o, l)| (o.clone(), l.base))
                .collect(),
        )
    }

    /// Whether a peer with vector `theirs` lacks entries that were
    /// compacted here: it cannot catch up from the log and takes a
    /// [`BaseFrame`] (a new node, or a member back after being left out of
    /// the barrier, ADR-0157 §6).
    pub fn needs_base(&self, theirs: &VersionVector) -> bool {
        self.logs.iter().any(|(o, l)| l.base > theirs.get(o))
    }

    /// Folds the entries every member holds (`stable`, the pointwise
    /// minimum of the members' vectors) into the base (ADR-0157 §6). Of
    /// the folded readable entries only the one that won each register is
    /// kept; unreadable ones are kept as they are, to pass them on.
    ///
    /// A tombstone that won its register is dropped in two rounds: the
    /// first time it is stable, the `frontier` (pointwise maximum of the
    /// members' vectors) is noted; once `stable` covers that frontier,
    /// every op a member made before it saw the tombstone is folded too,
    /// so no older write can bring the value back. Tombstones stamped
    /// after `cluster_ms` + [`crate::skew::FUTURE_MS`] (a clock from the
    /// future) are never dropped: later writes of other nodes may carry
    /// smaller stamps.
    ///
    /// Devices are not members but keep the state too: `devices_ms` is the
    /// time by which every known device has synced (`u64::MAX`: there are
    /// none). A tombstone goes only [`DEVICE_MARGIN_MS`] before it, so a
    /// phone that was off all the while still learns of the deletion.
    pub fn compact(
        &mut self,
        stable: &VersionVector,
        frontier: &VersionVector,
        cluster_ms: u64,
        devices_ms: u64,
    ) -> Compacted {
        let mut out = Compacted::default();
        let mut folded = Vec::new();
        for (origin, log) in &mut self.logs {
            let upto = stable.get(origin).min(log.contiguous);
            if upto <= log.base {
                continue;
            }
            let rest = log.entries.split_off(&(upto + 1));
            let done = std::mem::replace(&mut log.entries, rest);
            log.base_hash = done.get(&upto).map(|(_, h)| h.clone());
            log.base = upto;
            folded.extend(done.into_values().map(|(e, _)| e));
        }
        out.folded = folded.len();
        out.gone.extend(folded.iter().map(|e| e.op_id));
        out.gone.extend(self.kept.values().map(|k| k.entry.op_id));
        for entry in folded {
            self.keep(entry);
        }
        let limit = cluster_ms.saturating_add(crate::skew::FUTURE_MS);
        let round = self.rounds.keys().next_back().map_or(1, |r| r + 1);
        let mut new_round = false;
        let mut gone = Vec::new();
        for (register, kept) in &mut self.kept {
            let Some(op) = kept.entry.open() else {
                continue;
            };
            if !op.body.is_tombstone() || op.hlc.wall_ms > limit {
                continue;
            }
            match kept.round.and_then(|r| self.rounds.get(&r)) {
                None => {
                    kept.round = Some(round);
                    new_round = true;
                }
                Some(r)
                    if stable.covers(&r.frontier)
                        && r.at_ms.saturating_add(DEVICE_MARGIN_MS) <= devices_ms =>
                {
                    gone.push((register.clone(), op.op_id));
                    out.forgotten_ms = out.forgotten_ms.max(op.hlc.wall_ms);
                }
                Some(_) => {}
            }
        }
        if new_round {
            self.rounds.insert(
                round,
                Round {
                    frontier: frontier.clone(),
                    at_ms: cluster_ms,
                },
            );
        }
        for (register, op_id) in &gone {
            self.kept.remove(register);
            if self
                .winners
                .get(register)
                .is_some_and(|w| w.stamp.1 == *op_id)
            {
                self.winners.remove(register);
            }
        }
        out.tombstones = gone;
        self.drop_unused_rounds();
        for held in self.kept().chain(self.entries()) {
            out.gone.remove(&held.op_id);
        }
        out
    }

    fn drop_unused_rounds(&mut self) {
        let used: BTreeSet<u64> = self.kept.values().filter_map(|k| k.round).collect();
        self.rounds.retain(|r, _| used.contains(r));
    }

    fn keep(&mut self, entry: Entry) {
        self.keep_in(entry, None);
    }

    fn keep_in(&mut self, entry: Entry, round: Option<u64>) {
        let Some(op) = entry.open() else {
            self.opaque.insert((entry.origin.clone(), entry.seq), entry);
            return;
        };
        let register = op.body.register();
        let stamp: Stamp = (op.hlc, op.op_id);
        let newer = self.kept.get(&register).is_none_or(|k| {
            k.entry
                .open()
                .is_none_or(|held| (held.hlc, held.op_id) < stamp)
        });
        if newer {
            self.kept.insert(register, Kept { entry, round });
        }
    }

    /// Compacted entries kept: the winners of their registers and the
    /// unreadable ones. With [`NodeLog::gapless`] they are what this node
    /// materialises.
    pub fn kept(&self) -> impl Iterator<Item = &Entry> {
        self.kept
            .values()
            .map(|k| &k.entry)
            .chain(self.opaque.values())
    }

    /// The kept entries with the round each waits for, the rounds and where
    /// each log was compacted: what a node stores ([`Stored`], without the
    /// log above the heads).
    pub fn stored(&self) -> Stored {
        Stored {
            heads: self.heads(),
            kept: self
                .kept
                .values()
                .map(|k| (k.entry.clone(), k.round))
                .chain(self.opaque.values().map(|e| (e.clone(), None)))
                .collect(),
            rounds: self.rounds.clone(),
            entries: Vec::new(),
        }
    }

    /// Where each compacted log goes on.
    pub fn heads(&self) -> BTreeMap<String, Head> {
        self.logs
            .iter()
            .filter_map(|(o, l)| {
                Some((
                    o.clone(),
                    Head {
                        seq: l.base,
                        hash: l.base_hash.clone()?,
                    },
                ))
            })
            .collect()
    }

    /// Everything a peer with vector `theirs` lacks, in the order to send
    /// it: the entries of the log, and before them the base with its kept
    /// entries if the peer lacks compacted ones ([`BaseFrame`]) and `pacer`
    /// lets them through. An op of a run ([`is_run_log`]) that the peer
    /// holds in the log of a server is left out.
    pub fn catch_up(&self, theirs: &VersionVector, pacer: &mut BasePacer) -> Vec<Message> {
        let mut out = Vec::new();
        if self.needs_base(theirs) && pacer.allows(Instant::now()) {
            let heads: Vec<(String, Head)> = self.heads().into_iter().collect();
            for part in heads.chunks(MAX_BASE_HEADS) {
                out.push(Message::Base(BaseFrame {
                    heads: part.iter().cloned().collect(),
                    done: false,
                }));
            }
            out.extend(self.kept().map(|e| Message::Op(e.frame())));
            out.push(Message::Base(BaseFrame {
                heads: BTreeMap::new(),
                done: true,
            }));
        }
        out.extend(
            self.missing_for(theirs)
                .iter()
                .filter(|e| {
                    !is_run_log(&e.origin)
                        || !self
                            .places
                            .get(&e.op_id)
                            .is_some_and(|p| p.iter().any(|(o, s)| theirs.get(o) >= *s))
                })
                .map(|e| Message::Op(e.frame())),
        );
        out
    }

    /// Goes on from the base of a peer: every entry up to its heads is
    /// either among the entries it sent or was superseded. Entries above
    /// the heads stay, this node's own unsent ones too.
    ///
    /// `None` if the base came damaged and was not taken.
    pub fn adopt(&mut self, from: &Adoption) -> Option<Adopted> {
        if from.broken {
            return None;
        }
        let mut folded = Vec::new();
        for (origin, head) in &from.heads {
            let log = self.logs.entry(origin.clone()).or_default();
            if head.seq <= log.base
                || log
                    .entries
                    .get(&head.seq)
                    .is_some_and(|(_, h)| *h != head.hash)
            {
                continue;
            }
            let rest = log.entries.split_off(&(head.seq + 1));
            let below = std::mem::replace(&mut log.entries, rest);
            folded.extend(below.into_values().map(|(e, _)| e));
            log.base = head.seq;
            log.base_hash = Some(head.hash.clone());
            if log.contiguous < head.seq {
                log.contiguous = head.seq;
                log.join_waiting();
            }
        }
        let mut out = Adopted::default();
        out.gone.extend(folded.iter().map(|e| e.op_id));
        out.gone.extend(self.kept().map(|e| e.op_id));
        out.gone.extend(&from.ops);
        for entry in folded {
            self.keep(entry);
        }
        for entry in &from.kept {
            // Above our base: it is in the log already.
            if entry.seq <= self.base(&entry.origin) {
                self.note_winner(entry);
                self.keep(entry.clone());
            }
        }
        let lost: Vec<(String, Op)> = self
            .kept
            .iter()
            .filter(|(_, k)| {
                let origin = &k.entry.origin;
                !from.ops.contains(&k.entry.op_id)
                    && from
                        .heads
                        .get(origin)
                        .is_some_and(|h| k.entry.seq <= h.seq && h.seq <= self.base(origin))
            })
            .filter_map(|(r, k)| Some((r.clone(), k.entry.open()?)))
            .collect();
        for (register, op) in &lost {
            self.kept.remove(register);
            if self
                .winners
                .get(register)
                .is_some_and(|w| w.stamp.1 == op.op_id)
            {
                self.winners.remove(register);
            }
        }
        self.drop_unused_rounds();
        out.cleared = lost.into_iter().map(|(_, op)| op).collect();
        for held in self.kept().chain(self.entries()) {
            out.gone.remove(&held.op_id);
        }
        Some(out)
    }

    /// Entries a peer with vector `theirs` lacks, by origin and `seq`. Only
    /// the gapless part is sent: the peer could not place the rest yet.
    pub fn missing_for(&self, theirs: &VersionVector) -> Vec<Entry> {
        let mut out = Vec::new();
        for (origin, log) in &self.logs {
            let from = (theirs.get(origin) + 1).max(log.base + 1);
            if from > log.contiguous {
                continue;
            }
            out.extend(
                log.entries
                    .range(from..=log.contiguous)
                    .map(|(_, (e, _))| e.clone()),
            );
        }
        out
    }

    /// Held entries of a range (gapless or waiting). Compacted ones come
    /// only with the whole base ([`NodeLog::catch_up`]).
    pub fn range(&self, range: &Range) -> Vec<Entry> {
        let Some(log) = self.logs.get(&range.origin) else {
            return Vec::new();
        };
        if range.from > range.to {
            return Vec::new();
        }
        log.entries
            .range(range.from..=range.to)
            .map(|(_, (e, _))| e.clone())
            .collect()
    }

    /// The holes behind waiting entries: what to ask peers for.
    pub fn gaps(&self) -> Vec<Range> {
        self.logs
            .iter()
            .filter_map(|(origin, log)| {
                let (first, _) = log.entries.range(log.contiguous + 1..).next()?;
                Some(Range {
                    origin: origin.clone(),
                    from: log.contiguous + 1,
                    to: first - 1,
                })
            })
            .collect()
    }

    /// Every held entry, by origin and `seq`.
    pub fn entries(&self) -> impl Iterator<Item = &Entry> {
        self.logs
            .values()
            .flat_map(|l| l.entries.values().map(|(e, _)| e))
    }

    /// The gapless entries only (what a node persists and restores).
    pub fn gapless(&self) -> impl Iterator<Item = &Entry> {
        self.logs
            .values()
            .flat_map(|l| l.entries.range(..=l.contiguous).map(|(_, (e, _))| e))
    }

    /// Number of held entries.
    pub fn len(&self) -> usize {
        self.logs.values().map(|l| l.entries.len()).sum()
    }

    /// Whether no entry is held.
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Digest of the state the held entries materialise.
    pub fn digest(&self) -> Digest {
        Digest::from_leaves(self.winners.iter().map(|(r, w)| (r.as_str(), w.stamp.1)))
    }

    /// The stamp of the op that won `register` ([`OpBody::register`]).
    ///
    /// [`OpBody::register`]: crate::op::OpBody::register
    pub fn winner(&self, register: &str) -> Option<&Stamp> {
        self.winners.get(register).map(|w| &w.stamp)
    }

    /// The op that won `register`: what a node materialises for it
    /// (SYNC-020).
    pub fn winning_op(&self, register: &str) -> Option<Op> {
        let w = self.winners.get(register)?;
        let entry = self
            .logs
            .get(&w.origin)
            .and_then(|l| l.entries.get(&w.seq))
            .map(|(e, _)| e)
            .or_else(|| self.kept.get(register).map(|k| &k.entry))?;
        entry.open().filter(|op| op.op_id == w.stamp.1)
    }

    /// Every register with the stamp that won it.
    pub fn winners(&self) -> impl Iterator<Item = (&str, &Stamp)> {
        self.winners.iter().map(|(r, w)| (r.as_str(), &w.stamp))
    }

    /// Held entries whose op falls in one of `parts` (digest repair).
    pub fn entries_in(&self, parts: &BTreeSet<String>) -> Vec<Entry> {
        if parts.is_empty() {
            return Vec::new();
        }
        self.kept()
            .chain(self.entries())
            .filter(|e| {
                e.open()
                    .is_some_and(|op| parts.contains(&partition(&op.body.register())))
            })
            .cloned()
            .collect()
    }
}

/// Partition of a register: `kind/profile/bucket` (the bucket is the first
/// hex digit of the register's SHA-256).
pub fn partition(register: &str) -> String {
    let mut parts = register.split('\u{1f}');
    let kind = parts.next().unwrap_or("");
    let profile = parts.next().unwrap_or("");
    let bucket = Sha256::digest(register.as_bytes())[0] >> 4;
    format!("{kind}/{profile}/{bucket:x}")
}

/// Digest of a materialised state: a hash per partition over its registers
/// and the op that won each, and a root hash over the partitions.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Digest {
    /// [`DIGEST_VERSION`].
    pub v: u32,
    pub root: String,
    /// Hash by partition ([`partition`]).
    pub parts: BTreeMap<String, String>,
}

impl Digest {
    /// The digest of `(register, winning op)` pairs (any order).
    pub fn from_leaves<'a>(leaves: impl IntoIterator<Item = (&'a str, OpId)>) -> Self {
        let mut by_part: BTreeMap<String, BTreeMap<&'a str, OpId>> = BTreeMap::new();
        for (register, op_id) in leaves {
            by_part
                .entry(partition(register))
                .or_default()
                .insert(register, op_id);
        }
        let parts: BTreeMap<String, String> = by_part
            .into_iter()
            .map(|(p, leaves)| {
                let mut h = Sha256::new();
                for (register, op_id) in leaves {
                    h.update(register.as_bytes());
                    h.update([0]);
                    h.update(op_id.to_string().as_bytes());
                    h.update([0]);
                }
                (p, hex(&h.finalize()))
            })
            .collect();
        let mut h = Sha256::new();
        for (p, hash) in &parts {
            h.update(p.as_bytes());
            h.update([0]);
            h.update(hash.as_bytes());
            h.update([0]);
        }
        Self {
            v: DIGEST_VERSION,
            root: hex(&h.finalize()),
            parts,
        }
    }

    /// Partitions that differ (present on one side only, or with another
    /// hash). Empty when the roots match or the versions differ.
    pub fn diff(&self, other: &Self) -> BTreeSet<String> {
        if self.v != other.v || self.root == other.root {
            return BTreeSet::new();
        }
        let keys: BTreeSet<&String> = self.parts.keys().chain(other.parts.keys()).collect();
        keys.into_iter()
            .filter(|k| self.parts.get(*k) != other.parts.get(*k))
            .cloned()
            .collect()
    }

    /// Checks sizes and hash formats.
    pub fn validate(&self) -> Result<(), Error> {
        let ok = is_hash(&self.root)
            && self.parts.len() <= MAX_DIGEST_PARTS
            && self.parts.iter().all(|(p, h)| p.len() <= 512 && is_hash(h));
        ok.then_some(()).ok_or(Error::Invalid("digest"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hlc::Hlc;
    use crate::op::OpBody;

    fn op(n: u128, origin: &str) -> Op {
        Op {
            op_id: OpId(uuid::Uuid::from_u128(n)),
            hlc: Hlc {
                wall_ms: 1_763_000_000_000 + n as u64,
                counter: 0,
                device: origin.into(),
            },
            aliases: Vec::new(),
            body: OpBody::Watched {
                profile: "default".into(),
                key: format!("tmdb:movie:{n}").parse().unwrap(),
            },
        }
    }

    /// SYNC-020: a peer that could not store the base gets it again soon,
    /// one that never takes it ever more rarely.
    #[test]
    fn the_base_is_sent_again_ever_more_rarely() {
        let start = Instant::now();
        let mut pacer = BasePacer::default();
        let mut sent = Vec::new();
        for secs in 0..4 * 3600 {
            if pacer.allows(start + Duration::from_secs(secs)) {
                sent.push(secs);
            }
        }
        assert_eq!(sent[..5], [0, 10, 30, 70, 150]);
        let last = &sent[sent.len() - 2..];
        assert_eq!(last[1] - last[0], BASE_AGAIN.as_secs());
    }

    /// SYNC-020: the winner is the same whatever order the entries come in,
    /// and is still there once compacted.
    #[test]
    fn the_winning_op_does_not_depend_on_the_order() {
        let mut ops = [op(1, "srv-a"), op(2, "srv-b")];
        ops[1].body = OpBody::Unwatch {
            profile: "default".into(),
            key: "tmdb:movie:1".parse().unwrap(),
        };
        let register = ops[0].body.register();
        assert_eq!(register, ops[1].body.register());
        let entries: Vec<Entry> = ops
            .iter()
            .map(|o| {
                let mut log = NodeLog::new(&o.hlc.device).unwrap();
                log.append_local(o.op_id, Payload::plain(o).unwrap())
            })
            .collect();
        for order in [[0, 1], [1, 0]] {
            let mut log = NodeLog::new("srv-c").unwrap();
            for i in order {
                log.insert(entries[i].clone(), &entries[i].hash());
            }
            assert_eq!(log.winning_op(&register).as_ref(), Some(&ops[1]));
            let all = log.vector();
            log.compact(&all, &all, 0, 0);
            assert_eq!(log.winning_op(&register).as_ref(), Some(&ops[1]));
        }
    }

    fn log_of(origin: &str, n: u128) -> (NodeLog, Vec<Entry>) {
        let mut log = NodeLog::new(origin).unwrap();
        let entries = (1..=n)
            .map(|i| {
                let o = op(i, origin);
                log.append_local(o.op_id, Payload::plain(&o).unwrap())
            })
            .collect();
        (log, entries)
    }

    #[test]
    fn entries_chain_and_out_of_order_ones_wait() {
        let (_, entries) = log_of("a", 4);
        assert_eq!(entries[0].prev, GENESIS);
        assert_eq!(entries[1].prev, entries[0].hash());
        let mut b = NodeLog::new("b").unwrap();
        let ins = |b: &mut NodeLog, e: &Entry| b.insert(e.clone(), &e.hash());
        assert_eq!(
            ins(&mut b, &entries[2]),
            Inserted::Gap {
                missing: Range {
                    origin: "a".into(),
                    from: 1,
                    to: 2
                }
            }
        );
        assert_eq!(b.vector().get("a"), 0);
        assert_eq!(b.gaps().len(), 1);
        assert!(matches!(ins(&mut b, &entries[0]), Inserted::New { ready } if ready.len() == 1));
        assert!(matches!(ins(&mut b, &entries[1]), Inserted::New { ready } if ready.len() == 2));
        assert_eq!(b.vector().get("a"), 3);
        assert_eq!(ins(&mut b, &entries[1]), Inserted::Duplicate);
        assert!(b.gaps().is_empty());
    }

    #[test]
    fn damaged_and_forked_entries_are_refused() {
        let (_, entries) = log_of("a", 2);
        let mut b = NodeLog::new("b").unwrap();
        let mut bad = entries[0].clone();
        bad.payload.body = bad.payload.body.replace("default", "defaulT");
        let r = b.insert(bad, &entries[0].hash());
        assert!(matches!(r, Inserted::Corrupt { want } if want.from == 1));
        assert!(b.is_empty());
        // A fork: a valid entry 1 of another chain after ours.
        b.insert(entries[0].clone(), &entries[0].hash());
        let (_, other) = log_of("a", 3);
        let mut fork = other[2].clone();
        fork.seq = 2;
        fork.prev = GENESIS.into();
        let h = fork.hash();
        assert!(matches!(b.insert(fork, &h), Inserted::Conflict { .. }));
        assert_eq!(b.vector().get("a"), 1);
    }

    #[test]
    fn missing_ranges_follow_the_vectors() {
        let (a, _) = log_of("a", 5);
        let mut theirs = VersionVector::default();
        theirs.raise("a", 2);
        let missing = a.missing_for(&theirs);
        assert_eq!(missing.iter().map(|e| e.seq).collect::<Vec<_>>(), [3, 4, 5]);
        assert_eq!(theirs.lacks(&a.vector()).len(), 1);
        assert!(a.vector().covers(&theirs));
    }

    #[test]
    fn digests_point_at_the_differing_partition() {
        let (a, _) = log_of("a", 6);
        let (mut b, _) = log_of("a", 5);
        assert_eq!(a.digest().diff(&a.digest()), BTreeSet::new());
        let diff = a.digest().diff(&b.digest());
        assert_eq!(diff.len(), 1);
        let repair = a.entries_in(&diff);
        assert!(repair.iter().any(|e| e.seq == 6));
        b = NodeLog::restore("a", a.entries().cloned()).unwrap().0;
        assert!(a.digest().diff(&b.digest()).is_empty());
        a.digest().validate().unwrap();
    }
}
