// SPDX-License-Identifier: MPL-2.0
//! Different clocks on the nodes (SYNC-018, ADR-0157 §3).
//!
//! Time only orders conflicting writes (last writer wins); it never decides
//! whether data arrived (that is the node logs' job, [`crate::nodelog`]).
//! So a node with a wrong clock must not be able to win every conflict or
//! drag the others into its future:
//!
//! - **Offset measurement.** Two linked nodes swap a `time` message with
//!   four stamps, as NTP does ([`Sample::from_stamps`]); the last few
//!   samples of a peer are smoothed by their median, a step larger than
//!   [`FUTURE_MS`] counts at once.
//! - **Cluster time.** The physical part of the HLC is this node's clock
//!   plus the median of the offsets to the peers measured lately, this
//!   node's own zero included ([`ClusterTime::offset_ms`]). One node with
//!   its clock in 2031 does not move the median of the others, and its own
//!   new ops get a normal time once it has met them. With two nodes the
//!   earlier clock wins: a clock in the future is the harmful one.
//! - **Ops from the future.** An op more than [`FUTURE_MS`] ahead of the
//!   cluster time is applied all the same (no data is lost), but it goes to
//!   the conflict log ([`ClusterTime::conflicts`]), does not drag this
//!   node's clock, and its origin gets the status «часы расходятся».
//! - A clock that jumps back never breaks the HLC: it does not go back.
//!   The one exception: a node whose own clock was far in the future
//!   stamped its ops there; once its peers have shown the right time, its
//!   HLC comes back to the cluster time ([`ClusterTime::tick`]), or it
//!   would stamp in the future for years. Its earlier ops stay as they
//!   are: the others hold them in their conflict log.
//!
//! The process has one cluster time ([`ClusterTime::global`]): every
//! transport feeds it and every clock of this node reads it
//! ([`cluster_ms`]). Tests make their own with [`ClusterTime::with_clock`]
//! to simulate nodes with skewed clocks in one process.

use std::collections::{BTreeMap, VecDeque};
use std::fmt;
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};

use crate::hlc::{Hlc, HlcClock, system_ms};
use crate::op::{Op, OpId};

/// An op stamped further ahead of the cluster time than this comes "from
/// the future"; a peer whose offset to the cluster time is larger has the
/// status «часы расходятся». ADR-0157 §3: 10 minutes.
pub const FUTURE_MS: u64 = 10 * 60 * 1000;

/// A cluster offset smaller than this is measurement noise and is not
/// applied: LAN clocks with NTP agree to a few milliseconds.
pub const DEADBAND_MS: u64 = 2_000;

/// Samples with a longer round trip are dropped: half of it bounds the
/// error of the offset.
pub const MAX_RTT_MS: u64 = 10_000;

/// Samples kept per peer; their median is the peer's offset.
pub const SAMPLES: usize = 5;

/// A peer's offset counts for the cluster time this long after its last
/// sample ("available neighbours"); links measure every
/// [`MEASURE_INTERVAL_MS`].
pub const PEER_TTL_MS: u64 = 10 * 60 * 1000;

/// How often a link measures the offset again. The first measurement is
/// right after the handshake, so «часы расходятся» shows within a minute.
pub const MEASURE_INTERVAL_MS: u64 = 30 * 1000;

/// Entries of the conflict log kept; the oldest go first.
pub const MAX_CONFLICTS: usize = 256;

/// One offset measurement to a peer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Sample {
    /// Peer clock minus this clock, ms.
    pub offset_ms: i64,
    /// Network round trip, ms.
    pub rtt_ms: u64,
}

impl Sample {
    /// The NTP formulas: `t1` this node sent the request, `t2` the peer got
    /// it, `t3` the peer answered, `t4` this node got the answer (each by
    /// the clock of the node that took it). `None` for stamps that do not
    /// fit (`t4` before `t1`) or a round trip over [`MAX_RTT_MS`].
    pub fn from_stamps(t1: u64, t2: u64, t3: u64, t4: u64) -> Option<Self> {
        let (t1, t2, t3, t4) = (
            i128::from(t1),
            i128::from(t2),
            i128::from(t3),
            i128::from(t4),
        );
        if t4 < t1 {
            return None;
        }
        // The peer's own processing time can only shorten the trip; a
        // slightly negative value (clock granularity) counts as zero.
        let rtt = ((t4 - t1) - (t3 - t2)).max(0);
        let offset = ((t2 - t1) + (t3 - t4)) / 2;
        let rtt_ms = u64::try_from(rtt).ok()?;
        if rtt_ms > MAX_RTT_MS {
            return None;
        }
        Some(Self {
            offset_ms: i64::try_from(offset).ok()?,
            rtt_ms,
        })
    }
}

/// An op from the future in the conflict log.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FutureOp {
    pub op_id: OpId,
    /// The node that stamped it.
    pub device: String,
    /// Its HLC physical part.
    pub wall_ms: u64,
    /// The cluster time when it arrived here.
    pub cluster_ms: u64,
}

impl FutureOp {
    /// How far ahead of the cluster time it was, ms.
    pub fn ahead_ms(&self) -> u64 {
        self.wall_ms.saturating_sub(self.cluster_ms)
    }
}

/// The clock of one peer as this node sees it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PeerClock {
    pub device: String,
    /// Peer clock minus the cluster time, ms (`None` before a measurement).
    pub offset_ms: Option<i64>,
    /// Round trip of the last sample, ms.
    pub rtt_ms: Option<u64>,
    /// When it was measured last (this node's physical clock), ms.
    pub measured_ms: Option<u64>,
    /// «Часы расходятся»: the offset is over [`FUTURE_MS`], or the peer
    /// sent an op from the future and has not been measured since.
    pub diverged: bool,
}

/// What the app and the admin show about clocks.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ClockStatus {
    /// Cluster time minus this node's clock, ms (0 inside the dead band).
    pub offset_ms: i64,
    /// This node's own clock is more than [`FUTURE_MS`] off the cluster.
    pub diverged: bool,
    /// Peers by device id.
    pub peers: Vec<PeerClock>,
    /// Ops from the future seen, oldest first.
    pub conflicts: usize,
}

impl ClockStatus {
    /// Whether anything shows «часы расходятся».
    pub fn any_diverged(&self) -> bool {
        self.diverged || self.peers.iter().any(|p| p.diverged)
    }
}

#[derive(Debug, Default)]
struct Peer {
    samples: VecDeque<Sample>,
    measured_ms: Option<u64>,
    /// Physical time this node saw an op from the future of this peer.
    future_ms: Option<u64>,
}

impl Peer {
    fn offset(&self) -> Option<i64> {
        median(self.samples.iter().map(|s| s.offset_ms).collect())
    }

    fn fresh(&self, physical_ms: u64) -> bool {
        self.measured_ms
            .is_some_and(|at| physical_ms.saturating_sub(at) <= PEER_TTL_MS)
    }
}

#[derive(Debug, Default)]
struct Inner {
    peers: BTreeMap<String, Peer>,
    conflicts: VecDeque<FutureOp>,
}

type Clock = Arc<dyn Fn() -> u64 + Send + Sync>;

/// Cluster time of one node: offsets to its peers, the conflict log of ops
/// from the future and its physical clock. Cheap to clone; clones share
/// the state.
#[derive(Clone)]
pub struct ClusterTime {
    inner: Arc<Mutex<Inner>>,
    clock: Clock,
}

impl fmt::Debug for ClusterTime {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ClusterTime")
            .field("offset_ms", &self.offset_ms(self.physical_ms()))
            .finish_non_exhaustive()
    }
}

impl Default for ClusterTime {
    fn default() -> Self {
        Self::with_clock(Arc::new(system_ms))
    }
}

fn lock(m: &Mutex<Inner>) -> MutexGuard<'_, Inner> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Median of `v`; of an even count the lower middle (the earlier clock).
fn median(mut v: Vec<i64>) -> Option<i64> {
    if v.is_empty() {
        return None;
    }
    v.sort_unstable();
    Some(v[(v.len() - 1) / 2])
}

fn add_signed(ms: u64, offset: i64) -> u64 {
    if offset >= 0 {
        ms.saturating_add(offset.unsigned_abs())
    } else {
        ms.saturating_sub(offset.unsigned_abs())
    }
}

impl ClusterTime {
    /// The cluster time of this process, on the system clock.
    pub fn global() -> &'static Self {
        static GLOBAL: OnceLock<ClusterTime> = OnceLock::new();
        GLOBAL.get_or_init(Self::default)
    }

    /// A cluster time on its own physical clock (tests: a node whose clock
    /// is days or years off, or drifts).
    pub fn with_clock(clock: Arc<dyn Fn() -> u64 + Send + Sync>) -> Self {
        Self {
            inner: Arc::default(),
            clock,
        }
    }

    /// This node's physical clock, Unix ms.
    pub fn physical_ms(&self) -> u64 {
        (self.clock)()
    }

    /// Cluster time now, Unix ms.
    pub fn now(&self) -> u64 {
        self.now_at(self.physical_ms())
    }

    /// Cluster time when this node's physical clock reads `physical_ms`.
    pub fn now_at(&self, physical_ms: u64) -> u64 {
        add_signed(physical_ms, self.offset_ms(physical_ms))
    }

    /// Whether a peer confirmed the time lately. After a jump of this
    /// node's clock it is false until the next measurement.
    pub fn is_measured(&self) -> bool {
        let physical_ms = self.physical_ms();
        lock(&self.inner)
            .peers
            .values()
            .any(|p| p.fresh(physical_ms) && !p.samples.is_empty())
    }

    /// Cluster time minus this node's clock, ms: the median of the fresh
    /// peer offsets and this node's zero; 0 inside [`DEADBAND_MS`].
    pub fn offset_ms(&self, physical_ms: u64) -> i64 {
        let raw = self.raw_offset(&lock(&self.inner), physical_ms);
        if raw.unsigned_abs() < DEADBAND_MS {
            0
        } else {
            raw
        }
    }

    fn raw_offset(&self, inner: &Inner, physical_ms: u64) -> i64 {
        let mut all = vec![0];
        all.extend(
            inner
                .peers
                .values()
                .filter(|p| p.fresh(physical_ms))
                .filter_map(Peer::offset),
        );
        median(all).unwrap_or(0)
    }

    /// Stamps a local event of `clock` at physical time `physical_ms` on the
    /// cluster time. If this node's own clock is more than [`FUTURE_MS`]
    /// ahead of its peers and the HLC ran ahead with it (it stamped while
    /// alone), the HLC comes back to the cluster time first. A clock that
    /// merely jumped back is behind its peers, so its HLC stays monotonic.
    pub fn tick(&self, clock: &mut HlcClock, physical_ms: u64) -> Hlc {
        let raw = self.raw_offset(&lock(&self.inner), physical_ms);
        let now = self.now_at(physical_ms);
        let own_clock_ahead = raw < 0 && raw.unsigned_abs() > FUTURE_MS;
        if own_clock_ahead && clock.last().wall_ms > now.saturating_add(FUTURE_MS) {
            clock.rebase(now);
        }
        clock.tick(now)
    }

    /// Adds a measurement of `peer` taken at `physical_ms`.
    pub fn sample(&self, peer: &str, sample: Sample, physical_ms: u64) {
        let mut inner = lock(&self.inner);
        let p = inner.peers.entry(peer.to_owned()).or_default();
        // A step (a clock set by hand, an NTP step, a jump back) counts at
        // once instead of waiting for the median to turn.
        if p.offset()
            .is_some_and(|o| o.abs_diff(sample.offset_ms) > FUTURE_MS)
        {
            p.samples.clear();
        }
        if p.samples.len() == SAMPLES {
            p.samples.pop_front();
        }
        p.samples.push_back(sample);
        p.measured_ms = Some(physical_ms);
    }

    /// Notes an op that arrived at `physical_ms`. Returns true for an op
    /// from the future: it went to the conflict log and its origin shows
    /// «часы расходятся». The op is applied either way.
    pub fn note_op(&self, op: &Op, physical_ms: u64) -> bool {
        let cluster_ms = self.now_at(physical_ms);
        if op.hlc.wall_ms <= cluster_ms.saturating_add(FUTURE_MS) {
            return false;
        }
        let mut inner = lock(&self.inner);
        if !inner.conflicts.iter().any(|c| c.op_id == op.op_id) {
            if inner.conflicts.len() == MAX_CONFLICTS {
                inner.conflicts.pop_front();
            }
            inner.conflicts.push_back(FutureOp {
                op_id: op.op_id,
                device: op.hlc.device.clone(),
                wall_ms: op.hlc.wall_ms,
                cluster_ms,
            });
        }
        inner
            .peers
            .entry(op.hlc.device.clone())
            .or_default()
            .future_ms = Some(physical_ms);
        true
    }

    /// The conflict log: ops from the future, oldest first.
    pub fn conflicts(&self) -> Vec<FutureOp> {
        lock(&self.inner).conflicts.iter().cloned().collect()
    }

    /// Whether `device` shows «часы расходятся».
    pub fn diverged(&self, device: &str) -> bool {
        self.status_at(self.physical_ms())
            .peers
            .iter()
            .any(|p| p.device == device && p.diverged)
    }

    /// The clock status now.
    pub fn status(&self) -> ClockStatus {
        self.status_at(self.physical_ms())
    }

    /// The clock status when the physical clock reads `physical_ms`.
    pub fn status_at(&self, physical_ms: u64) -> ClockStatus {
        let inner = lock(&self.inner);
        let raw = self.raw_offset(&inner, physical_ms);
        let offset_ms = if raw.unsigned_abs() < DEADBAND_MS {
            0
        } else {
            raw
        };
        let peers = inner
            .peers
            .iter()
            .map(|(device, p)| {
                let fresh = p.fresh(physical_ms);
                let offset = p.offset().filter(|_| fresh).map(|o| o.saturating_sub(raw));
                let far = offset.is_some_and(|o| o.unsigned_abs() > FUTURE_MS);
                let future = p
                    .future_ms
                    .is_some_and(|at| p.measured_ms.is_none_or(|m| m < at) || !fresh);
                PeerClock {
                    device: device.clone(),
                    offset_ms: offset,
                    rtt_ms: p.samples.back().map(|s| s.rtt_ms).filter(|_| fresh),
                    measured_ms: p.measured_ms,
                    diverged: far || future,
                }
            })
            .collect();
        ClockStatus {
            offset_ms,
            diverged: raw.unsigned_abs() > FUTURE_MS,
            peers,
            conflicts: inner.conflicts.len(),
        }
    }

    /// Forgets a peer (it left the family).
    pub fn forget(&self, device: &str) {
        lock(&self.inner).peers.remove(device);
    }
}

/// Cluster time of this process now, Unix ms ([`ClusterTime::global`]).
pub fn cluster_ms() -> u64 {
    ClusterTime::global().now()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    const DAY: i64 = 24 * 3600 * 1000;

    fn fixed(ms: u64) -> (ClusterTime, Arc<AtomicU64>) {
        let now = Arc::new(AtomicU64::new(ms));
        let c = now.clone();
        (
            ClusterTime::with_clock(Arc::new(move || c.load(Ordering::SeqCst))),
            now,
        )
    }

    fn s(offset_ms: i64) -> Sample {
        Sample {
            offset_ms,
            rtt_ms: 4,
        }
    }

    #[test]
    fn ntp_formulas() {
        // Peer 1000 ms ahead, 10 ms each way, 2 ms to answer.
        let got = Sample::from_stamps(100, 1110, 1112, 122).unwrap();
        assert_eq!(
            got,
            Sample {
                offset_ms: 1000,
                rtt_ms: 20
            }
        );
        // Peer 5 years behind.
        let back = 5 * 365 * DAY;
        let t1 = 2_000_000_000_000_u64;
        let t2 = t1 + 3 - back.unsigned_abs();
        let got = Sample::from_stamps(t1, t2, t2 + 1, t1 + 7).unwrap();
        assert_eq!(got.offset_ms, -back);
        assert_eq!(got.rtt_ms, 6);
        assert!(Sample::from_stamps(10, 0, 0, 5).is_none());
        assert!(Sample::from_stamps(0, 0, 0, MAX_RTT_MS + 1).is_none());
    }

    /// SYNC-020: after a jump of the clock no peer has confirmed the time.
    #[test]
    fn a_jump_of_the_clock_makes_the_time_unmeasured() {
        let (c, now) = fixed(1_763_000_000_000);
        assert!(!c.is_measured());
        c.sample("srv-a", s(0), c.physical_ms());
        assert!(c.is_measured());
        now.fetch_add(200 * DAY.unsigned_abs(), Ordering::SeqCst);
        assert!(!c.is_measured());
        c.sample("srv-a", s(-200 * DAY), c.physical_ms());
        assert!(c.is_measured());
    }

    #[test]
    fn one_wrong_clock_does_not_move_the_median() {
        let (t, _) = fixed(1_000);
        t.sample("a", s(30), 1_000);
        t.sample("b", s(-20), 1_000);
        t.sample("future", s(5 * 365 * DAY), 1_000);
        // Median of {0, 30, -20, 5y} (lower middle) is 0, then dead band.
        assert_eq!(t.offset_ms(1_000), 0);
        let st = t.status_at(1_000);
        assert!(!st.diverged);
        let flagged: Vec<_> = st.peers.iter().filter(|p| p.diverged).collect();
        assert_eq!(flagged.len(), 1);
        assert_eq!(flagged[0].device, "future");
    }

    #[test]
    fn a_wrong_clock_follows_its_peers() {
        // This node is 5 years ahead; both peers are right.
        let (t, _) = fixed(1_000);
        let back = -5 * 365 * DAY;
        t.sample("a", s(back), 1_000);
        t.sample("b", s(back + 50), 1_000);
        assert_eq!(t.offset_ms(1_000), back + 50);
        assert!(t.status_at(1_000).diverged);
        // Two nodes: the earlier clock wins.
        let (two, _) = fixed(1_000);
        two.sample("a", s(back), 1_000);
        assert_eq!(two.offset_ms(1_000), back);
        let (right, _) = fixed(1_000);
        right.sample("wrong", s(-back), 1_000);
        assert_eq!(right.offset_ms(1_000), 0);
        assert!(right.diverged("wrong"));
    }

    #[test]
    fn samples_are_smoothed_and_go_stale() {
        let (t, _) = fixed(0);
        for o in [10_000, 10_100, 99_000, 9_900, 10_050] {
            t.sample("a", s(o), 0);
        }
        t.sample("b", s(10_000), 0);
        // Peer a: median of its samples (10 050); cluster: lower middle.
        assert_eq!(t.offset_ms(0), 10_000);
        assert_eq!(t.offset_ms(PEER_TTL_MS + 1), 0);
        assert_eq!(t.status_at(PEER_TTL_MS + 1).peers[0].offset_ms, None);
    }

    #[test]
    fn a_step_counts_at_once() {
        let (t, _) = fixed(0);
        for _ in 0..SAMPLES {
            t.sample("a", s(0), 0);
            t.sample("b", s(0), 0);
        }
        // This clock jumped back an hour: both peers are an hour ahead now.
        let hour = 3_600_000;
        t.sample("a", s(hour), 1);
        t.sample("b", s(hour), 1);
        assert_eq!(t.offset_ms(1), hour);
    }

    #[test]
    fn small_offsets_are_noise() {
        let (t, _) = fixed(0);
        t.sample("a", s(1_500), 0);
        assert_eq!(t.offset_ms(0), 0);
        assert_eq!(t.now_at(77), 77);
    }

    #[test]
    fn ops_from_the_future_go_to_the_conflict_log() {
        use crate::hlc::Hlc;
        use crate::op::OpBody;
        let (t, now) = fixed(1_000_000);
        let op = |wall_ms: u64| Op {
            op_id: OpId::new_v7(),
            hlc: Hlc {
                wall_ms,
                counter: 0,
                device: "b".into(),
            },
            aliases: Vec::new(),
            body: OpBody::Setting {
                key: "k".into(),
                value: None,
            },
        };
        assert!(!t.note_op(&op(1_000_000 + FUTURE_MS), 1_000_000));
        let far = op(1_000_000 + FUTURE_MS + 1);
        assert!(t.note_op(&far, 1_000_000));
        assert!(t.note_op(&far, 1_000_000));
        let log = t.conflicts();
        assert_eq!(log.len(), 1);
        assert_eq!(log[0].ahead_ms(), FUTURE_MS + 1);
        assert!(t.diverged("b"));
        // A measurement after it that shows a right clock clears the flag;
        // the conflict log keeps the op.
        now.store(1_000_100, Ordering::SeqCst);
        t.sample("b", s(3), 1_000_100);
        assert!(!t.diverged("b"));
        assert_eq!(t.status().conflicts, 1);
    }
}
