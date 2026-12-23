// SPDX-License-Identifier: MPL-2.0
//! Different clocks on the nodes (SYNC-018, ADR-0157 §3), simulated: every
//! node has its own physical clock (a day ahead or behind, five years
//! ahead, a jump back by an hour, a drift of 1 s a minute), measures the
//! offsets to the others with `time` frames, writes the same fields and
//! gets the ops of the others late, in any order and twice. The state
//! converges the same on every node, a later write wins over an earlier
//! one of a node with a clock five years ahead, and «часы расходятся»
//! shows within a minute.

use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use pa_library::progress::{self, ContinueQuery, PositionReport, Thresholds};
use pa_library::rusqlite::Connection;
use pa_model::{MediaKey, MediaKind};
use pa_sync::proto::{self, Message, TimeFrame};
use pa_sync::skew::{ClusterTime, FUTURE_MS, Sample};
use pa_sync::{Hlc, Op, OpBody, OpId, Replica};

const T0: u64 = 1_763_000_000_000;
const SEC: u64 = 1_000;
const MIN: u64 = 60 * SEC;
const HOUR: u64 = 60 * MIN;
const DAY: u64 = 24 * HOUR;
const YEARS_5: u64 = 5 * 365 * DAY;

/// Physical clock of a node at real time `t`.
type Skew = Arc<dyn Fn(u64) -> u64 + Send + Sync>;

fn ahead(by: u64) -> Skew {
    Arc::new(move |t| t + by)
}

fn behind(by: u64) -> Skew {
    Arc::new(move |t| t - by)
}

/// Jumps back by `by` at real time `at` (NTP step, a BIOS battery).
fn jumps_back(at: u64, by: u64) -> Skew {
    Arc::new(move |t| if t >= at { t - by } else { t })
}

/// Runs 1 s a minute fast from `T0`.
fn drifts() -> Skew {
    Arc::new(|t| t + (t - T0) / 60)
}

/// Deterministic pseudo-random numbers (a test needs no `rand`).
struct Lcg(u64);

impl Lcg {
    fn next(&mut self) -> u64 {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        self.0 >> 33
    }

    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }
}

struct Node {
    id: String,
    skew: Skew,
    time: ClusterTime,
    replica: Replica,
    conn: Connection,
}

/// A cluster on one simulated real clock.
struct Sim {
    real: Arc<AtomicU64>,
    nodes: Vec<Node>,
    /// Ops on the way: (deliver at real time, to node, op).
    wire: Vec<(u64, usize, Op)>,
    /// Real time of each write, by op id: to check "later wins".
    written: Vec<(u64, Op)>,
    rng: Lcg,
}

fn title(n: u64) -> MediaKey {
    format!("tmdb:movie:{}", n + 1).parse().unwrap()
}

fn progress(n: u64, position_ms: u64) -> OpBody {
    OpBody::ProgressUpsert {
        profile: "default".into(),
        key: title(n),
        kind: MediaKind::Movie,
        position_ms,
        duration_ms: None,
    }
}

impl Sim {
    fn new(seed: u64, skews: Vec<(&str, Skew)>) -> Self {
        let real = Arc::new(AtomicU64::new(T0));
        let nodes = skews
            .into_iter()
            .map(|(id, skew)| {
                let (r, s) = (real.clone(), skew.clone());
                let time = ClusterTime::with_clock(Arc::new(move || s(r.load(Ordering::SeqCst))));
                Node {
                    id: id.to_owned(),
                    skew,
                    replica: Replica::with_time(id, time.clone()).unwrap(),
                    time,
                    conn: pa_library::open_in_memory().unwrap(),
                }
            })
            .collect();
        Self {
            real,
            nodes,
            wire: Vec::new(),
            written: Vec::new(),
            rng: Lcg(seed),
        }
    }

    fn now(&self) -> u64 {
        self.real.load(Ordering::SeqCst)
    }

    fn advance(&self, ms: u64) {
        self.real.fetch_add(ms, Ordering::SeqCst);
    }

    fn idx(&self, id: &str) -> usize {
        self.nodes.iter().position(|n| n.id == id).unwrap()
    }

    /// One `time` exchange from `a` to `b` over the wire format, with a
    /// few ms of latency each way.
    fn measure(&mut self, a: usize, b: usize) {
        let t = self.now();
        let (ask, answer_at, back_at) = (t, t + 3, t + 7);
        let ask = TimeFrame::ask((self.nodes[a].skew)(ask));
        let wire = proto::encode(&Message::Time(ask)).unwrap();
        let Message::Time(got) = proto::decode(&wire).unwrap() else {
            panic!("not a time frame");
        };
        let at_b = (self.nodes[b].skew)(answer_at);
        let answer = got.answer(at_b, at_b + 1).unwrap();
        let wire = proto::encode(&Message::Time(answer)).unwrap();
        let Message::Time(back) = proto::decode(&wire).unwrap() else {
            panic!("not a time frame");
        };
        let t4 = (self.nodes[a].skew)(back_at);
        let sample = back.sample(t4).unwrap();
        let peer = self.nodes[b].id.clone();
        self.nodes[a].time.sample(&peer, sample, t4);
    }

    /// Every node measures every other (a full mesh of links).
    fn measure_all(&mut self) {
        let n = self.nodes.len();
        for a in 0..n {
            for b in 0..n {
                if a != b {
                    self.measure(a, b);
                }
            }
        }
    }

    /// Node `i` writes `body` now; the op goes to every other node with a
    /// random delay of up to `max_delay`, some twice.
    fn write(&mut self, i: usize, body: OpBody, max_delay: u64) -> Op {
        let node = &mut self.nodes[i];
        let physical = i64::try_from((node.skew)(self.real.load(Ordering::SeqCst))).unwrap();
        let op = node.replica.record(&node.conn, body, physical).unwrap();
        let now = self.now();
        self.written.push((now, op.clone()));
        for to in 0..self.nodes.len() {
            if to == i {
                continue;
            }
            let copies = 1 + self.rng.below(2);
            for _ in 0..copies {
                let at = now + self.rng.below(max_delay + 1);
                self.wire.push((at, to, op.clone()));
            }
        }
        op
    }

    /// Delivers the ops due by now, in random order.
    fn deliver_due(&mut self) {
        let now = self.now();
        let mut due: Vec<_> = Vec::new();
        self.wire.retain(|w| {
            if w.0 <= now {
                due.push(w.clone());
                false
            } else {
                true
            }
        });
        while !due.is_empty() {
            let k = usize::try_from(self.rng.below(due.len() as u64)).unwrap();
            let (_, to, op) = due.swap_remove(k);
            let node = &mut self.nodes[to];
            let physical = i64::try_from((node.skew)(now)).unwrap();
            node.replica.receive(&op, physical).unwrap();
        }
    }

    /// Delivers everything still on the way.
    fn drain(&mut self) {
        let last = self.wire.iter().map(|w| w.0).max().unwrap_or(0);
        let now = self.now();
        if last > now {
            self.advance(last - now);
        }
        self.deliver_due();
    }

    fn assert_converged(&self, what: &str) {
        let first = self.nodes[0].replica.state();
        for n in &self.nodes[1..] {
            assert_eq!(
                n.replica.state(),
                first,
                "{what}: {} differs from {}",
                n.id,
                self.nodes[0].id
            );
        }
    }

    /// No stamp ran ahead of real time by more than `slack`: nobody was
    /// dragged into the future of a wrong clock.
    fn assert_not_dragged(&self, slack: u64, what: &str) {
        let real = self.now();
        for (_, op) in &self.written {
            assert!(
                op.hlc.wall_ms <= real + slack,
                "{what}: {} stamped {} ms ahead of real time",
                op.hlc.device,
                op.hlc.wall_ms - real
            );
        }
    }

    /// For each title, the write that won is the latest in real time, as
    /// long as the runner-up was written at least `gap` earlier.
    fn assert_later_wins(&self, gap: u64, what: &str) {
        let state = self.nodes[0].replica.state();
        for (key, reg) in &state.progress {
            let mut writes: Vec<&(u64, Op)> = self
                .written
                .iter()
                .filter(|(_, op)| match &op.body {
                    OpBody::ProgressUpsert { key: k, .. } => *k == key.1,
                    _ => false,
                })
                .collect();
            writes.sort_by_key(|(t, _)| *t);
            let (last_t, last) = writes[writes.len() - 1];
            if writes.len() >= 2 && last_t - writes[writes.len() - 2].0 < gap {
                continue;
            }
            assert_eq!(
                reg.stamp.1, last.op_id,
                "{what}: {} — the write of {} at real {} lost",
                key.1, last.hlc.device, last_t
            );
        }
    }

    /// A random run: writes every few seconds on random nodes, delays up
    /// to a minute, a `time` round every 30 s.
    fn run(&mut self, steps: usize) {
        self.measure_all();
        let mut next_measure = self.now() + 30 * SEC;
        let n = self.nodes.len() as u64;
        for step in 0..steps {
            let pause = SEC + self.rng.below(20 * SEC);
            self.advance(pause);
            if self.now() >= next_measure {
                self.measure_all();
                next_measure = self.now() + 30 * SEC;
            }
            let i = usize::try_from(self.rng.below(n)).unwrap();
            let t = self.rng.below(4);
            self.write(i, progress(t, step as u64 * 1_000), MIN);
            self.deliver_due();
        }
        self.drain();
    }
}

/// Edits on the same titles spaced wider than the error of the cluster
/// time (dead band, half a round trip, the smoothing lag of a drifting
/// clock) are ordered by real time.
const ORDER_GAP: u64 = 10 * SEC;

#[test]
fn a_day_ahead_and_a_day_behind_converge() {
    for seed in 1..=8 {
        let mut sim = Sim::new(
            seed,
            vec![("a", ahead(0)), ("b", ahead(DAY)), ("c", behind(DAY))],
        );
        sim.run(300);
        sim.assert_converged("±1 day");
        sim.assert_later_wins(ORDER_GAP, "±1 day");
        sim.assert_not_dragged(ORDER_GAP, "±1 day");
        // Every node runs on the cluster time of the majority.
        for n in &sim.nodes {
            let off = i64::try_from(sim.now()).unwrap() - i64::try_from(n.time.now()).unwrap();
            assert!(off.abs() < 3_000, "{} is {off} ms off", n.id);
        }
        let a = sim.idx("a");
        assert!(sim.nodes[a].time.diverged("b"));
        assert!(sim.nodes[a].time.diverged("c"));
        assert!(!sim.nodes[a].time.status().diverged);
        assert!(sim.nodes[sim.idx("b")].time.status().diverged);
    }
}

#[test]
fn five_years_ahead_does_not_win_later_writes() {
    for seed in 1..=8 {
        let mut sim = Sim::new(
            seed,
            vec![
                ("a", ahead(0)),
                ("b", ahead(0)),
                ("c", ahead(0)),
                ("future", ahead(YEARS_5)),
            ],
        );
        sim.run(300);
        sim.assert_converged("+5 years");
        sim.assert_later_wins(ORDER_GAP, "+5 years");
        sim.assert_not_dragged(ORDER_GAP, "+5 years");
        for n in &sim.nodes {
            assert!(
                n.time.conflicts().is_empty(),
                "{}: no op from the future",
                n.id
            );
        }
    }
}

#[test]
fn five_years_ahead_with_two_nodes() {
    // Two nodes cannot outvote each other: the earlier clock wins, as the
    // one in the future is the harmful one.
    let mut sim = Sim::new(7, vec![("a", ahead(0)), ("future", ahead(YEARS_5))]);
    sim.run(200);
    sim.assert_converged("2 nodes, +5 years");
    sim.assert_later_wins(ORDER_GAP, "2 nodes, +5 years");
    sim.assert_not_dragged(ORDER_GAP, "2 nodes, +5 years");
}

#[test]
fn a_write_of_the_future_node_loses_to_a_later_one_in_any_order() {
    for later_first in [false, true] {
        let mut sim = Sim::new(
            3,
            vec![("a", ahead(0)), ("b", ahead(0)), ("future", ahead(YEARS_5))],
        );
        sim.measure_all();
        let (a, f) = (sim.idx("a"), sim.idx("future"));
        let early = sim.write(f, progress(1, 111), 0);
        sim.advance(2 * SEC);
        let late = sim.write(a, progress(1, 222), 0);
        // Deliver the two in both orders.
        sim.wire
            .sort_by_key(|w| (w.2.op_id == late.op_id) != later_first);
        let wire = std::mem::take(&mut sim.wire);
        for (_, to, op) in wire {
            let node = &mut sim.nodes[to];
            let physical = i64::try_from((node.skew)(sim.real.load(Ordering::SeqCst))).unwrap();
            node.replica.receive(&op, physical).unwrap();
        }
        sim.assert_converged("future vs later");
        let st = sim.nodes[0].replica.state();
        let won = &st.progress[&("default".to_owned(), title(1))];
        assert_eq!(won.value.position_ms, 222, "later_first = {later_first}");
        assert!(early.hlc < late.hlc);
    }
}

#[test]
fn a_clock_that_jumps_back_an_hour_keeps_the_hlc_monotonic() {
    for seed in 1..=8 {
        let jump_at = T0 + 30 * MIN;
        let mut sim = Sim::new(
            seed,
            vec![
                ("a", ahead(0)),
                ("b", ahead(0)),
                ("c", jumps_back(jump_at, HOUR)),
            ],
        );
        sim.run(700);
        assert!(sim.now() > jump_at + HOUR, "the run crosses the jump");
        sim.assert_converged("jump back");
        sim.assert_not_dragged(ORDER_GAP, "jump back");
        // Writes of the jumping node never go back.
        let mut last = None;
        for (_, op) in sim.written.iter().filter(|(_, op)| op.hlc.device == "c") {
            if let Some(prev) = &last {
                assert!(op.hlc > *prev, "c went back: {} after {prev}", op.hlc);
            }
            last = Some(op.hlc.clone());
        }
        // Once measured again, its writes are ordered by real time.
        let mut after = Sim::new(
            seed,
            vec![("a", ahead(0)), ("b", ahead(0)), ("c", behind(HOUR))],
        );
        after.run(200);
        after.assert_converged("an hour behind");
        after.assert_later_wins(ORDER_GAP, "an hour behind");
    }
}

#[test]
fn a_clock_drifting_a_second_a_minute_converges() {
    for seed in 1..=8 {
        let mut sim = Sim::new(
            seed,
            vec![("a", ahead(0)), ("b", ahead(0)), ("drift", drifts())],
        );
        sim.run(800);
        let d = sim.idx("drift");
        let fast = (sim.nodes[d].skew)(sim.now()) - sim.now();
        assert!(fast > 2 * MIN, "the drift added up: {fast} ms");
        sim.assert_converged("drift");
        sim.assert_later_wins(ORDER_GAP, "drift");
        sim.assert_not_dragged(ORDER_GAP, "drift");
    }
}

#[test]
fn all_skews_at_once_converge() {
    for seed in 1..=16 {
        let mut sim = Sim::new(
            seed,
            vec![
                ("a", ahead(0)),
                ("b", ahead(0)),
                ("c", ahead(0)),
                ("day", ahead(DAY)),
                ("night", behind(DAY)),
                ("future", ahead(YEARS_5)),
                ("drift", drifts()),
            ],
        );
        sim.run(400);
        sim.assert_converged("all skews");
        sim.assert_later_wins(ORDER_GAP, "all skews");
        sim.assert_not_dragged(ORDER_GAP, "all skews");
    }
}

#[test]
fn clocks_diverge_warning_within_a_minute() {
    let mut sim = Sim::new(
        5,
        vec![("a", ahead(0)), ("b", ahead(0)), ("future", ahead(YEARS_5))],
    );
    let (a, f) = (sim.idx("a"), sim.idx("future"));
    assert!(!sim.nodes[a].time.diverged("future"));
    // The links come up: the first `time` round is right after the
    // handshake, then every 30 s.
    let start = sim.now();
    sim.measure_all();
    sim.advance(SEC);
    assert!(sim.now() - start < MIN);
    assert!(sim.nodes[a].time.diverged("future"));
    assert!(sim.nodes[f].time.status().diverged, "the node itself knows");
    assert!(sim.nodes[f].time.status().any_diverged());
    assert!(!sim.nodes[a].time.status().diverged);
}

#[test]
fn an_op_from_the_future_is_applied_flagged_and_does_not_drag() {
    // `future` wrote while it had not met anyone: its op is stamped five
    // years ahead. It still arrives, but goes to the conflict log.
    let mut sim = Sim::new(
        9,
        vec![("a", ahead(0)), ("b", ahead(0)), ("future", ahead(YEARS_5))],
    );
    let (a, f) = (sim.idx("a"), sim.idx("future"));
    let lone = sim.write(f, progress(7, 777), 0);
    assert!(lone.hlc.wall_ms > sim.now() + FUTURE_MS);
    sim.deliver_due();
    sim.assert_converged("op from the future");
    let st = sim.nodes[a].replica.state();
    assert_eq!(
        st.progress[&("default".to_owned(), title(7))]
            .value
            .position_ms,
        777
    );
    let log = sim.nodes[a].time.conflicts();
    assert_eq!(log.len(), 1);
    assert_eq!(log[0].op_id, lone.op_id);
    assert_eq!(log[0].device, "future");
    assert!(log[0].ahead_ms() > YEARS_5 - HOUR);
    assert!(sim.nodes[a].time.diverged("future"));
    // Nobody else follows it into the future.
    let next = sim.write(a, progress(8, 1), 0);
    assert!(next.hlc.wall_ms <= sim.now() + SEC);
    // Measured, the node writes on normal time again; the flag stays until
    // a measurement shows a clock in range, which it does not here.
    sim.measure_all();
    let fixed = sim.write(f, progress(9, 9), 0);
    assert!(fixed.hlc.wall_ms <= sim.now() + 3 * SEC);
    assert!(sim.nodes[a].time.diverged("future"));
}

#[test]
fn a_restart_remembers_the_stamps_it_applied() {
    // The phone's clock is a minute ahead of the TV's. The TV applies the
    // phone's edit, the hub acks everything (empty outbox), the TV
    // restarts and the user moves on: the newer edit must win.
    let movie = title(0);
    let (tv_conn, phone_conn) = (
        pa_library::open_in_memory().unwrap(),
        pa_library::open_in_memory().unwrap(),
    );
    let mut phone = Replica::new("phone").unwrap();
    let first = phone
        .record(&phone_conn, progress(0, 1_000), (T0 + MIN) as i64)
        .unwrap();
    let mut tv = Replica::new("tv").unwrap();
    tv.receive_saved(&tv_conn, &first, T0 as i64).unwrap();
    assert_eq!(pa_sync::outbox::len(&tv_conn).unwrap(), 0);
    let mut tv = Replica::new("tv").unwrap();
    let saved = pa_sync::outbox::newest_hlc(&tv_conn).unwrap().unwrap();
    assert!(saved > first.hlc, "the clock after the applied op is saved");
    tv.clock_mut().observe(&saved, T0).unwrap();
    let second = tv
        .record(&tv_conn, progress(0, 2_000), (T0 + SEC) as i64)
        .unwrap();
    assert!(second.hlc > first.hlc);
    let mut state = pa_sync::SyncState::default();
    state.apply(&second);
    state.apply(&first);
    assert_eq!(
        state.progress[&("default".to_owned(), movie)]
            .value
            .position_ms,
        2_000
    );
    // Its own stamps survive an acked outbox too.
    pa_sync::outbox::ack(&tv_conn, second.op_id).unwrap();
    assert_eq!(
        pa_sync::outbox::newest_hlc(&tv_conn).unwrap(),
        Some(second.hlc)
    );
}

fn film() -> MediaKey {
    "tmdb:movie:603".parse().unwrap()
}

/// A node whose clock is off by `skew_ms` and that knows it from its peer.
fn skewed(skew_ms: i64) -> (Replica, ClusterTime) {
    let clock = T0.saturating_add_signed(skew_ms);
    let time = ClusterTime::with_clock(Arc::new(move || clock));
    time.sample(
        "phone",
        Sample {
            offset_ms: -skew_ms,
            rtt_ms: 2,
        },
        clock,
    );
    (Replica::with_time("pc", time.clone()).unwrap(), time)
}

fn save(conn: &mut Connection, pc: &mut Replica, position_ms: u64, now_ms: u64) -> i64 {
    let report = PositionReport {
        profile_id: 1,
        key: film(),
        kind: MediaKind::Movie,
        position_ms,
        duration_ms: Some(120 * MIN),
    };
    let now = i64::try_from(now_ms).unwrap();
    progress::report_position(conn, pc, &Thresholds::default(), &report, now)
        .unwrap()
        .updated_at_ms
}

fn position(conn: &Connection) -> u64 {
    progress::get(conn, 1, &film())
        .unwrap()
        .unwrap()
        .position_ms
}

/// The op of a phone with the right clock that stopped at `position_ms`.
fn stopped_on_the_phone(position_ms: u64, wall_ms: u64) -> Op {
    Op {
        op_id: OpId::new_v7(),
        hlc: Hlc {
            wall_ms,
            counter: 0,
            device: "phone".into(),
        },
        aliases: Vec::new(),
        body: OpBody::ProgressUpsert {
            profile: "default".into(),
            key: film(),
            kind: MediaKind::Movie,
            position_ms,
            duration_ms: Some(120 * MIN),
        },
    }
}

/// BUG-236: the clock of the PC is five minutes fast. It stops the film at
/// minute 40, three minutes later the phone stops it at minute 43: the PC
/// has minute 43 in its library, not only in the merged state.
#[test]
fn a_later_position_lands_on_a_device_with_a_fast_clock() {
    let ahead = 5 * MIN;
    let (mut pc, _) = skewed(ahead.cast_signed());
    let mut conn = pa_library::open_in_memory().unwrap();
    let at = save(&mut conn, &mut pc, 40 * MIN, T0 + ahead);
    assert_eq!(at, T0.cast_signed(), "the row has the time of the op");
    let op = stopped_on_the_phone(43 * MIN, T0 + 3 * MIN);
    let now = (T0 + ahead + 3 * MIN).cast_signed();
    assert!(pc.receive_into(&conn, &op, now).unwrap());
    assert_eq!(position(&conn), 43 * MIN);
}

/// The marks have the time of their ops, too.
#[test]
fn a_mark_on_a_device_with_a_fast_clock_has_the_cluster_time() {
    let ahead = 5 * MIN;
    let (mut pc, _) = skewed(ahead.cast_signed());
    let mut conn = pa_library::open_in_memory().unwrap();
    let now = (T0 + ahead).cast_signed();
    let at = |conn: &Connection| {
        progress::get(conn, 1, &film())
            .unwrap()
            .unwrap()
            .updated_at_ms
    };
    progress::mark_watched(&mut conn, &mut pc, 1, &film(), now).unwrap();
    assert_eq!(at(&conn), T0.cast_signed());
    progress::mark_unwatched(&mut conn, &mut pc, 1, &film(), now).unwrap();
    assert_eq!(at(&conn), T0.cast_signed());
}

/// The clock of the PC is five minutes slow and the app was restarted (the
/// merged state is in memory only): an older op that comes again does not
/// take the position back.
#[test]
fn an_older_position_does_not_come_back_on_a_device_with_a_slow_clock() {
    // The median of two takes the earlier clock, so a third node agrees
    // with the phone.
    let behind = 5 * MIN;
    let (mut pc, time) = skewed(-behind.cast_signed());
    time.sample(
        "tv",
        Sample {
            offset_ms: behind.cast_signed(),
            rtt_ms: 2,
        },
        T0 - behind,
    );
    let mut conn = pa_library::open_in_memory().unwrap();
    let at = save(&mut conn, &mut pc, 40 * MIN, T0 - behind);
    assert_eq!(at, T0.cast_signed());
    let mut pc = Replica::with_time("pc", time).unwrap();
    let op = stopped_on_the_phone(30 * MIN, T0 - 3 * MIN);
    pc.receive_into(&conn, &op, (T0 - behind).cast_signed())
        .unwrap();
    assert_eq!(position(&conn), 40 * MIN);
}

/// A change of the past (a mark of a tracker, the state of a media server)
/// keeps its own time: it was not read from this device's clock.
#[test]
fn an_imported_moment_keeps_its_time() {
    let (mut pc, _) = skewed((5 * MIN).cast_signed());
    let mut conn = pa_library::open_in_memory().unwrap();
    let long_ago = T0 - 30 * DAY;
    let at = save(&mut conn, &mut pc, 40 * MIN, long_ago);
    assert_eq!(at, long_ago.cast_signed());

    // Hidden from «Continue» since then: an import does not bring it back.
    let shown = |conn: &Connection| {
        progress::continue_watching(conn, &Thresholds::default(), 1, &ContinueQuery::default())
            .unwrap()
            .len()
    };
    assert_eq!(shown(&conn), 1);
    let now = (T0 + 5 * MIN).cast_signed();
    progress::hide_from_continue(&conn, 1, &film(), now).unwrap();
    save(&mut conn, &mut pc, 41 * MIN, long_ago + MIN);
    assert_eq!(shown(&conn), 0);
    save(&mut conn, &mut pc, 42 * MIN, T0 + 5 * MIN);
    assert_eq!(shown(&conn), 1);
}
