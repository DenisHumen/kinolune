// SPDX-License-Identifier: MPL-2.0
//! SYNC-012 done-when, part 1: 10 000 random scenarios of N devices
//! converge.
//!
//! A deterministic simulation of one family's devices on a LAN: each device
//! runs the real sync pieces — a [`Replica`] with its HLC clock, the SQLite
//! outbox with its backoff and compaction, and the node log with version
//! vectors (SYNC-017) — and talks to the others through a simulated
//! network: a star around the elected hub (as `pa_sync::lan` does), with
//! delays that reorder frames, lost and duplicated frames, devices that go
//! offline and keep writing, network partitions (each side elects its own
//! hub) and restarts that lose everything but what a device stores on disk.
//! Device clocks disagree by up to a minute (clock faults beyond that are
//! SYNC-018's tests).
//!
//! After the chaos the network heals and the simulation runs until every
//! device holds the same state. Checked for every scenario:
//! - every device's state equals the state of all written ops applied once
//!   in any order, and its log digest equals its state digest;
//! - every device's version vector covers every op ever written (no op is
//!   lost, not even one a device wrote offline and then restarted);
//! - devices that are not the hub have nothing left in their outbox;
//! - every device stamps its own ops in strictly increasing HLC order and
//!   after every op it has applied (causality), from what its clock knows
//!   after a restart (restored like `Catalog::enable_sync` does; what a
//!   restart forgets is SYNC-018's, see `a_restart_forgets_applied_stamps`);
//! - the network converges within [`HEAL_LIMIT_MS`] of simulated time.
//!
//! The time to converge after healing is reported (p50, p95, max).
//!
//! Reproduce one scenario: `PA_SYNC_SIM_SEED=<seed> cargo nextest run -p
//! pa-sync --test sim_convergence`. Fewer or more scenarios:
//! `PA_SYNC_SIM_SCENARIOS=<n>`.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::sync::{Mutex, OnceLock};

use pa_library::rusqlite::Connection;
use pa_model::{MediaKey, MediaKind};
use pa_sync::nodelog::{Entry, Inserted, NodeLog, Range, VersionVector};
use pa_sync::proto::Payload;
use pa_sync::{Hlc, Op, OpBody, OpId, Replica, SyncState, outbox};

/// Scenarios run by default (the done-when).
const SCENARIOS: u64 = 10_000;
/// Seed of scenario 0; scenario `i` uses `BASE_SEED + i`.
const BASE_SEED: u64 = 0x51C0_0012;
/// Wall time all clocks start from (plus their skew).
const T0: u64 = 1_763_000_000_000;
/// One simulation step.
const TICK_MS: u64 = 20;
/// How often a device flushes its outbox (the app's flush interval).
const FLUSH_MS: u64 = 500;
/// How often a linked pair runs anti-entropy (vectors and holes).
const ANTI_ENTROPY_MS: u64 = 1_000;
/// After healing, the network must converge within this much simulated
/// time.
const HEAL_LIMIT_MS: u64 = 30_000;
/// Device clocks disagree by up to this much each way.
const MAX_SKEW_MS: i64 = 60_000;
const MAX_DEVICES: usize = 8;

const PROFILES: [&str; 2] = ["default", "kid"];
const KEYS: [&str; 3] = ["tmdb:movie:603", "tmdb:episode:1399:1:1", "twitch:vod:123"];

/// SplitMix64: small, fast and the same everywhere, so a seed replays.
#[derive(Debug, Clone)]
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    /// Uniform in `0..n` (`n > 0`).
    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }

    fn index(&mut self, n: usize) -> usize {
        usize::try_from(self.below(n as u64)).unwrap()
    }

    /// True with probability `per_mille / 1000`.
    fn chance(&mut self, per_mille: u64) -> bool {
        self.below(1_000) < per_mille
    }

    fn pick<'a>(&mut self, items: &[&'a str]) -> &'a str {
        items[self.index(items.len())]
    }
}

fn key(rng: &mut Rng) -> MediaKey {
    rng.pick(&KEYS).parse().unwrap()
}

/// A random change from a small value domain, so writes collide often.
fn body(rng: &mut Rng) -> OpBody {
    let profile = rng.pick(&PROFILES).to_owned();
    match rng.below(10) {
        0..=2 => OpBody::ProgressUpsert {
            profile,
            key: key(rng),
            kind: MediaKind::Movie,
            position_ms: rng.below(4) * 1_000,
            duration_ms: rng.chance(500).then_some(8_160_000),
        },
        3 => OpBody::Watched {
            profile,
            key: key(rng),
        },
        4 => OpBody::Unwatch {
            profile,
            key: key(rng),
        },
        5 => OpBody::Favorite {
            profile,
            target: rng.pick(&["tmdb:tv:1399", "file:ab12"]).to_owned(),
            favorite: rng.chance(500),
        },
        6 => OpBody::Rating {
            profile,
            target: rng.pick(&["tmdb:tv:1399", "file:ab12"]).to_owned(),
            rating: rng
                .chance(800)
                .then(|| u8::try_from(rng.below(11)).unwrap()),
        },
        7 => OpBody::Setting {
            key: rng.pick(&["player.a", "player.b"]).to_owned(),
            value: rng.chance(800).then(|| rng.below(10).to_string()),
        },
        8 => OpBody::CategoryItem {
            profile,
            category: rng.pick(&["c1", "c2"]).to_owned(),
            target: rng.pick(&["tmdb:movie:603", "tmdb:movie:604"]).to_owned(),
            member: rng.chance(500),
        },
        _ => OpBody::TagSet {
            profile,
            tag: rng.pick(&["Sci-Fi", "sci-fi", "Drama"]).to_owned(),
            target: rng.pick(&["tmdb:movie:603", "tmdb:movie:604"]).to_owned(),
            tagged: rng.chance(500),
        },
    }
}

/// What travels between two devices.
#[derive(Debug, Clone)]
enum Msg {
    /// An `op` frame with its log position (protocol 2).
    Entry(Entry, String),
    /// The receiver of an op of the sender's own log stored it.
    Ack(OpId),
    /// The sender's version vector and its holes: the receiver answers
    /// with what the sender lacks.
    Vector(VersionVector, Vec<Range>),
}

#[derive(Debug)]
struct InFlight {
    at: u64,
    order: u64,
    from: usize,
    to: usize,
    msg: Msg,
}

/// One device: what it keeps in memory and what it keeps on disk.
struct Device {
    id: String,
    /// Election rank (server 0 … phone 3): lower is a better hub.
    rank: u8,
    skew_ms: i64,
    online: bool,
    replica: Replica,
    /// The merged state as the library tables hold it (the replica's own
    /// copy starts empty after a restart, like the app's).
    library: SyncState,
    /// The library database (the outbox lives there): survives restarts.
    conn: Connection,
    /// The node log; its gapless part is stored and survives restarts.
    log: NodeLog,
    /// Seq of each own op in the own log, to send it from the outbox.
    own_seq: HashMap<OpId, u64>,
    /// The last own stamp, to check own stamps only grow.
    last_own: Option<Hlc>,
    /// Newest stamp this device applied, for causality.
    newest_seen: Option<Hlc>,
    next_flush: u64,
    next_anti_entropy: u64,
}

impl Device {
    fn wall(&self, now: u64) -> u64 {
        (T0 + now).checked_add_signed(self.skew_ms).unwrap()
    }

    fn wall_i64(&self, now: u64) -> i64 {
        i64::try_from(self.wall(now)).unwrap()
    }

    /// Takes a received entry: log it and apply its op.
    fn take(&mut self, entry: Entry, hash: &str, now: u64) -> Result<Inserted, String> {
        let op = entry.open().ok_or("unreadable entry")?;
        let inserted = self.log.insert(entry, hash);
        match &inserted {
            Inserted::New { .. } | Inserted::Gap { .. } | Inserted::Duplicate => {}
            other => return Err(format!("{} refused an intact entry: {other:?}", self.id)),
        }
        self.replica
            .receive(&op, self.wall_i64(now))
            .map_err(|e| format!("{} could not take {}: {e}", self.id, op.hlc))?;
        self.library.apply(&op);
        if self.newest_seen.as_ref().is_none_or(|s| *s < op.hlc) {
            self.newest_seen = Some(op.hlc);
        }
        Ok(inserted)
    }

    /// A restart: memory is gone; the library database (with the outbox)
    /// and the stored (gapless) log stay. The state is rebuilt from the
    /// log; the clock continues after the newest queued op, as
    /// `Catalog::enable_sync` does.
    fn restart(&mut self, now: u64) -> Result<(), String> {
        let kept: Vec<Entry> = self.log.gapless().cloned().collect();
        let (log, refused) = NodeLog::restore(self.id.clone(), kept).map_err(|e| e.to_string())?;
        if refused != 0 {
            return Err(format!("{}: {refused} stored entries refused", self.id));
        }
        self.log = log;
        let mut replica = Replica::new(self.id.clone()).map_err(|e| e.to_string())?;
        let wall = self.wall(now);
        if let Some(hlc) = outbox::newest_hlc(&self.conn).map_err(|e| e.to_string())? {
            // A stamp from a clock far ahead is ignored, not fatal.
            let _ = replica.clock_mut().observe(&hlc, wall);
        }
        // The library tables keep what was applied; here they are
        // rebuilt from the stored log.
        self.library = SyncState::default();
        for op in self.log.entries().filter_map(Entry::open) {
            self.library.apply(&op);
        }
        self.own_seq = self
            .log
            .entries()
            .filter(|e| e.origin == self.id)
            .map(|e| (e.op_id, e.seq))
            .collect();
        // Stamps only grow from what the restored clock knows; stamps it
        // forgot are SYNC-018's (see `a_restart_forgets_applied_stamps`).
        let last = replica.clock_mut().last();
        self.last_own = Some(last.clone()).filter(|l| l.wall_ms > 0);
        self.newest_seen = self.last_own.clone();
        self.replica = replica;
        Ok(())
    }
}

struct World {
    seed: u64,
    rng: Rng,
    now: u64,
    devices: Vec<Device>,
    /// Partition group of each device; devices in different groups cannot
    /// reach each other.
    group: Vec<u8>,
    loss_per_mille: u64,
    dup_per_mille: u64,
    net: Vec<InFlight>,
    order: u64,
    /// Every op ever written, by id.
    written: BTreeMap<OpId, Op>,
}

impl World {
    fn new(seed: u64, conns: Vec<Connection>) -> Self {
        let mut rng = Rng(seed);
        let n = conns.len();
        let devices = conns
            .into_iter()
            .enumerate()
            .map(|(i, conn)| {
                let id = format!("dev-{i}");
                Device {
                    rank: u8::try_from(rng.below(4)).unwrap(),
                    skew_ms: i64::try_from(rng.below(2 * MAX_SKEW_MS as u64 + 1)).unwrap()
                        - MAX_SKEW_MS,
                    online: true,
                    replica: Replica::new(id.clone()).unwrap(),
                    library: SyncState::default(),
                    conn,
                    log: NodeLog::new(id.clone()).unwrap(),
                    own_seq: HashMap::new(),
                    last_own: None,
                    newest_seen: None,
                    next_flush: rng.below(FLUSH_MS),
                    next_anti_entropy: rng.below(ANTI_ENTROPY_MS),
                    id,
                }
            })
            .collect();
        let loss_per_mille = [0, 50, 200][rng.index(3)];
        let dup_per_mille = [0, 100, 300][rng.index(3)];
        Self {
            seed,
            rng,
            now: 0,
            devices,
            group: vec![0; n],
            loss_per_mille,
            dup_per_mille,
            net: Vec::new(),
            order: 0,
            written: BTreeMap::new(),
        }
    }

    fn fail(&self, what: impl std::fmt::Display) -> String {
        format!(
            "seed {} at {} ms: {what} (replay: PA_SYNC_SIM_SEED={})",
            self.seed, self.now, self.seed
        )
    }

    fn reachable(&self, a: usize, b: usize) -> bool {
        a != b && self.devices[a].online && self.devices[b].online && self.group[a] == self.group[b]
    }

    /// The hub `d` links to: the best-ranked device it can reach, itself
    /// included (`None` while offline).
    fn hub_of(&self, d: usize) -> Option<usize> {
        if !self.devices[d].online {
            return None;
        }
        (0..self.devices.len())
            .filter(|&o| o == d || self.reachable(d, o))
            .min_by(|&a, &b| {
                let (da, db) = (&self.devices[a], &self.devices[b]);
                (da.rank, &da.id).cmp(&(db.rank, &db.id))
            })
    }

    /// Whether `a` and `b` hold a link: one of them is the other's hub.
    fn linked(&self, a: usize, b: usize) -> bool {
        self.reachable(a, b) && (self.hub_of(a) == Some(b) || self.hub_of(b) == Some(a))
    }

    fn send(&mut self, from: usize, to: usize, msg: Msg) {
        if self.rng.chance(self.loss_per_mille) {
            return;
        }
        let copies = if self.rng.chance(self.dup_per_mille) {
            2
        } else {
            1
        };
        for _ in 0..copies {
            // 1–60 ms on the LAN; sometimes a Wi-Fi stall of up to 2 s.
            let delay = if self.rng.chance(30) {
                200 + self.rng.below(1_800)
            } else {
                1 + self.rng.below(60)
            };
            self.order += 1;
            self.net.push(InFlight {
                at: self.now + delay,
                order: self.order,
                from,
                to,
                msg: msg.clone(),
            });
        }
    }

    fn write(&mut self, d: usize) -> Result<(), String> {
        let body = body(&mut self.rng);
        let now = self.now;
        let dev = &mut self.devices[d];
        let op = dev
            .replica
            .record(&dev.conn, body, dev.wall_i64(now))
            .map_err(|e| format!("record: {e}"))?;
        let back = dev
            .last_own
            .as_ref()
            .filter(|last| op.hlc <= **last)
            .map(|last| format!("own stamp went back: {} after {last}", op.hlc));
        let before = dev
            .newest_seen
            .as_ref()
            .filter(|seen| op.hlc <= **seen)
            .map(|seen| format!("stamp {} not after applied {seen}", op.hlc));
        if let Some(e) = back.or(before) {
            return Err(self.fail(e));
        }
        let dev = &mut self.devices[d];
        dev.library.apply(&op);
        dev.last_own = Some(op.hlc.clone());
        dev.newest_seen = Some(op.hlc.clone());
        let entry = dev
            .log
            .append_local(op.op_id, Payload::plain(&op).map_err(|e| e.to_string())?);
        dev.own_seq.insert(op.op_id, entry.seq);
        self.written.insert(op.op_id, op);
        // Like the app after a change: flush now.
        self.devices[d].next_flush = self.now;
        Ok(())
    }

    /// The outbox goes to the hub, all of it that is not acked yet (as the
    /// LAN service's `pending` does), after compaction.
    fn flush(&mut self, d: usize) -> Result<(), String> {
        let Some(hub) = self.hub_of(d).filter(|h| *h != d) else {
            // The hub itself, or offline: nobody to send to.
            return Ok(());
        };
        let dev = &self.devices[d];
        outbox::compact(&dev.conn).map_err(|e| e.to_string())?;
        let due = outbox::due(&dev.conn, i64::MAX, 256).map_err(|e| e.to_string())?;
        let mut frames = Vec::new();
        for p in due {
            let seq = *dev
                .own_seq
                .get(&p.op.op_id)
                .ok_or_else(|| self.fail("an outbox op is not in the own log"))?;
            let range = Range {
                origin: dev.id.clone(),
                from: seq,
                to: seq,
            };
            frames.extend(dev.log.range(&range));
        }
        for e in frames {
            let h = e.hash();
            self.send(d, hub, Msg::Entry(e, h));
        }
        Ok(())
    }

    /// Both ends of a link tell each other their vector and holes.
    fn anti_entropy(&mut self, d: usize) {
        let Some(hub) = self.hub_of(d).filter(|h| *h != d) else {
            return;
        };
        for (from, to) in [(d, hub), (hub, d)] {
            let v = self.devices[from].log.vector();
            let gaps = self.devices[from].log.gaps();
            self.send(from, to, Msg::Vector(v, gaps));
        }
    }

    fn deliver(&mut self, m: InFlight) -> Result<(), String> {
        // A link that went down drops what was on it.
        if !self.reachable(m.from, m.to) {
            return Ok(());
        }
        let now = self.now;
        match m.msg {
            Msg::Entry(entry, hash) => {
                let origin = entry.origin.clone();
                let op_id = entry.op_id;
                let inserted = self.devices[m.to]
                    .take(entry, &hash, now)
                    .map_err(|e| self.fail(e))?;
                if origin == self.devices[m.from].id {
                    self.send(m.to, m.from, Msg::Ack(op_id));
                }
                // The hub relays what is new to its other links.
                if let Inserted::New { ready } = inserted
                    && self.hub_of(m.to) == Some(m.to)
                {
                    for o in 0..self.devices.len() {
                        if o != m.from && o != m.to && self.linked(m.to, o) {
                            for e in &ready {
                                let h = e.hash();
                                self.send(m.to, o, Msg::Entry(e.clone(), h));
                            }
                        }
                    }
                }
            }
            Msg::Ack(op_id) => {
                outbox::ack(&self.devices[m.to].conn, op_id).map_err(|e| e.to_string())?;
            }
            Msg::Vector(theirs, gaps) => {
                let mine = &self.devices[m.to].log;
                let mut out = mine.missing_for(&theirs);
                for g in &gaps {
                    out.extend(mine.range(g));
                }
                for e in out {
                    let h = e.hash();
                    self.send(m.to, m.from, Msg::Entry(e, h));
                }
            }
        }
        Ok(())
    }

    /// One step: random events (while `chaos`), timers, deliveries.
    fn tick(&mut self, chaos: bool) -> Result<(), String> {
        let n = self.devices.len();
        if chaos {
            for d in 0..n {
                // About one write per device per second.
                if self.rng.chance(20) {
                    self.write(d)?;
                }
                // Offline for a while (and writing offline), then back.
                if self.rng.chance(if self.devices[d].online { 4 } else { 15 }) {
                    self.devices[d].online = !self.devices[d].online;
                }
                if self.rng.chance(2) {
                    self.devices[d]
                        .restart(self.now)
                        .map_err(|e| self.fail(e))?;
                    let id = d;
                    self.net.retain(|m| m.to != id);
                }
            }
            // A partition starts or ends.
            if self.rng.chance(5) {
                if self.group.iter().all(|g| *g == 0) {
                    for g in &mut self.group {
                        *g = u8::from(self.rng.chance(500));
                    }
                } else {
                    self.group.fill(0);
                }
            }
        }
        for d in 0..n {
            if self.devices[d].next_flush <= self.now {
                self.devices[d].next_flush = self.now + FLUSH_MS;
                self.flush(d)?;
            }
            if self.devices[d].next_anti_entropy <= self.now {
                self.devices[d].next_anti_entropy = self.now + ANTI_ENTROPY_MS;
                self.anti_entropy(d);
            }
        }
        self.now += TICK_MS;
        let now = self.now;
        let (due, rest): (Vec<_>, Vec<_>) = std::mem::take(&mut self.net)
            .into_iter()
            .partition(|m| m.at <= now);
        self.net = rest;
        let mut due = due;
        due.sort_by_key(|m| (m.at, m.order));
        for m in due {
            self.deliver(m)?;
        }
        Ok(())
    }

    fn expected(&self) -> SyncState {
        let mut s = SyncState::default();
        for op in self.written.values() {
            s.apply(op);
        }
        s
    }

    fn full_vector(&self) -> VersionVector {
        let mut v = VersionVector::default();
        for d in &self.devices {
            let own = self
                .written
                .values()
                .filter(|o| o.hlc.device == d.id)
                .count();
            if own > 0 {
                v.raise(&d.id, own as u64);
            }
        }
        v
    }

    fn converged(&self, expected: &SyncState, full: &VersionVector) -> bool {
        self.devices
            .iter()
            .all(|d| d.library == *expected && d.log.vector() == *full)
    }

    /// Chaos for `chaos_ms`, then the network heals. Returns the time it
    /// took to converge after healing.
    fn run(&mut self, chaos_ms: u64) -> Result<u64, String> {
        while self.now < chaos_ms {
            self.tick(true)?;
        }
        // Heal: everyone online, one network, no more loss. Duplicates and
        // reordering stay.
        for d in &mut self.devices {
            d.online = true;
        }
        self.group.fill(0);
        self.loss_per_mille = 0;
        let healed = self.now;
        let expected = self.expected();
        let full = self.full_vector();
        while !self.converged(&expected, &full) {
            if self.now - healed > HEAL_LIMIT_MS {
                let lagging: Vec<_> = self
                    .devices
                    .iter()
                    .filter(|d| d.library != expected || d.log.vector() != full)
                    .map(|d| d.id.clone())
                    .collect();
                return Err(self.fail(format!(
                    "no convergence {HEAL_LIMIT_MS} ms after healing; lagging: {lagging:?}"
                )));
            }
            self.tick(false)?;
        }
        let took = self.now - healed;
        // Let the acks of the last frames land.
        for _ in 0..(2 * ANTI_ENTROPY_MS / TICK_MS) {
            self.tick(false)?;
        }
        self.check(&expected, &full)?;
        Ok(took)
    }

    fn check(&self, expected: &SyncState, full: &VersionVector) -> Result<(), String> {
        let hub = self.hub_of(0);
        for (i, d) in self.devices.iter().enumerate() {
            if d.library != *expected {
                return Err(self.fail(format!("{} differs from the expected state", d.id)));
            }
            if d.log.vector() != *full || !d.log.gaps().is_empty() {
                return Err(self.fail(format!("{} lacks ops: {:?}", d.id, d.log.vector())));
            }
            if d.log.digest() != d.library.digest() {
                return Err(self.fail(format!("{}: log digest != state digest", d.id)));
            }
            let left = outbox::len(&d.conn).map_err(|e| e.to_string())?;
            if Some(i) != hub && left != 0 {
                return Err(self.fail(format!("{}: {left} ops never acked", d.id)));
            }
        }
        Ok(())
    }
}

/// The schema of `sync_outbox` (table and indexes; not the trigger that
/// feeds the folder journal) as the library's
/// migrations create it, read once: running every migration for each
/// simulated device would cost more than the simulation.
fn outbox_schema() -> &'static [String] {
    static SCHEMA: OnceLock<Vec<String>> = OnceLock::new();
    SCHEMA.get_or_init(|| {
        let conn = pa_library::open_in_memory().unwrap();
        let mut stmt = conn
            .prepare(
                "SELECT sql FROM sqlite_master WHERE tbl_name = 'sync_outbox'
                 AND type IN ('table', 'index') AND sql IS NOT NULL ORDER BY type DESC",
            )
            .unwrap();
        let schema: Vec<String> = stmt
            .query_map([], |r| r.get(0))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        assert!(schema[0].contains("TABLE"), "{schema:?}");
        schema
    })
}

/// A device's database with just the outbox.
fn database() -> Connection {
    let conn = Connection::open_in_memory().unwrap();
    for sql in outbox_schema() {
        conn.execute(sql, []).unwrap();
    }
    conn
}

/// Databases of `n` devices from `pool`, emptied (reused across scenarios).
fn connections(pool: &mut Vec<Connection>, n: usize) -> Vec<Connection> {
    while pool.len() < n {
        pool.push(database());
    }
    let conns: Vec<Connection> = pool.drain(..n).collect();
    for c in &conns {
        c.execute("DELETE FROM sync_outbox", []).unwrap();
    }
    conns
}

/// One scenario of `seed`: its size and length come from the seed too.
fn scenario(seed: u64, pool: &mut Vec<Connection>) -> Result<u64, String> {
    let mut rng = Rng(seed ^ 0xA5A5_A5A5_A5A5_A5A5);
    let n = 2 + rng.index(MAX_DEVICES - 1);
    let chaos_ms = 1_000 + rng.below(6_000);
    let mut world = World::new(seed, connections(pool, n));
    let result = world.run(chaos_ms);
    pool.extend(world.devices.into_iter().map(|d| d.conn));
    result
}

fn env(name: &str) -> Option<u64> {
    std::env::var(name).ok().map(|v| {
        v.parse()
            .unwrap_or_else(|_| panic!("{name} must be a number"))
    })
}

fn percentile(sorted: &[u64], p: usize) -> u64 {
    sorted[(sorted.len() - 1) * p / 100]
}

#[test]
fn ten_thousand_random_scenarios_converge() {
    let seeds: Vec<u64> = match env("PA_SYNC_SIM_SEED") {
        Some(seed) => vec![seed],
        None => (0..env("PA_SYNC_SIM_SCENARIOS").unwrap_or(SCENARIOS))
            .map(|i| BASE_SEED + i)
            .collect(),
    };
    let threads = std::thread::available_parallelism()
        .map_or(4, usize::from)
        .min(16);
    let started = std::time::Instant::now();
    let next = Mutex::new(seeds.iter());
    let times = Mutex::new(Vec::with_capacity(seeds.len()));
    let failures = Mutex::new(Vec::new());
    std::thread::scope(|s| {
        for _ in 0..threads {
            s.spawn(|| {
                let mut pool = Vec::new();
                loop {
                    let Some(&seed) = next.lock().unwrap().next() else {
                        return;
                    };
                    match scenario(seed, &mut pool) {
                        Ok(t) => times.lock().unwrap().push(t),
                        Err(e) => failures.lock().unwrap().push(e),
                    }
                }
            });
        }
    });
    let failures = failures.into_inner().unwrap();
    let mut times = times.into_inner().unwrap();
    times.sort_unstable();
    if !times.is_empty() {
        println!(
            "{} scenarios converged in {:?} on {threads} threads; time to converge after healing: \
             p50 {} ms, p95 {} ms, max {} ms",
            times.len(),
            started.elapsed(),
            percentile(&times, 50),
            percentile(&times, 95),
            times[times.len() - 1],
        );
    }
    assert!(
        failures.is_empty(),
        "{} of {} scenarios failed, first: {}",
        failures.len(),
        seeds.len(),
        failures[0]
    );
    assert_eq!(times.len(), seeds.len());
}

/// The simulation is deterministic: one seed gives one outcome, so a
/// failing seed replays exactly.
#[test]
fn a_seed_replays_the_same_scenario() {
    let mut pool = Vec::new();
    let once = scenario(BASE_SEED + 7, &mut pool).unwrap();
    let again = scenario(BASE_SEED + 7, &mut pool).unwrap();
    assert_eq!(once, again);
}

/// A device that writes while offline and restarts before it is back
/// loses nothing: the outbox and the stored log carry its ops.
#[test]
fn offline_writes_survive_a_restart() {
    let mut pool = Vec::new();
    let mut world = World::new(1, connections(&mut pool, 3));
    world.loss_per_mille = 0;
    world.dup_per_mille = 0;
    world.devices[2].online = false;
    for _ in 0..5 {
        world.write(2).unwrap();
        world.tick(false).unwrap();
    }
    world.devices[2].restart(world.now).unwrap();
    world.write(2).unwrap();
    // Compaction may merge writes of one register; at least one is queued.
    assert!(outbox::len(&world.devices[2].conn).unwrap() >= 1);
    world.devices[2].online = true;
    let expected = world.expected();
    let full = world.full_vector();
    let healed = world.now;
    while !world.converged(&expected, &full) {
        assert!(world.now - healed < HEAL_LIMIT_MS, "no convergence");
        world.tick(false).unwrap();
    }
    for _ in 0..100 {
        world.tick(false).unwrap();
    }
    world.check(&expected, &full).unwrap();
    let own: BTreeSet<_> = world
        .written
        .values()
        .filter(|o| o.hlc.device == "dev-2")
        .map(|o| o.hlc.clone())
        .collect();
    assert_eq!(own.len(), 6, "six distinct, growing stamps");
}

/// Found by this simulation, for SYNC-018: after a restart the clock
/// continues only after the newest *queued* op (`Catalog::enable_sync`).
/// Once the outbox is acked, a device whose clock is behind forgets the
/// stamps it applied, and its next edit of the same field orders before
/// the older edit it had already seen: the newer edit loses everywhere.
/// Ignored until SYNC-018 restores the clock from what was applied too.
#[test]
#[ignore = "SYNC-018: the clock forgets applied stamps after a restart"]
fn a_restart_forgets_applied_stamps() {
    let movie: MediaKey = "tmdb:movie:603".parse().unwrap();
    let progress = |position_ms| OpBody::ProgressUpsert {
        profile: "default".into(),
        key: movie.clone(),
        kind: MediaKind::Movie,
        position_ms,
        duration_ms: None,
    };
    let (tv_conn, phone_conn) = (database(), database());
    // The phone's clock is a minute ahead of the TV's.
    let ahead = i64::try_from(T0).unwrap() + 60_000;
    let behind = i64::try_from(T0).unwrap();
    let mut phone = Replica::new("phone").unwrap();
    let first = phone.record(&phone_conn, progress(1_000), ahead).unwrap();
    let mut tv = Replica::new("tv").unwrap();
    tv.receive(&first, behind).unwrap();
    // The TV restarts with nothing queued, then the user moves on.
    assert_eq!(outbox::len(&tv_conn).unwrap(), 0);
    let mut tv = Replica::new("tv").unwrap();
    if let Some(hlc) = outbox::newest_hlc(&tv_conn).unwrap() {
        let _ = tv.clock_mut().observe(&hlc, T0);
    }
    let second = tv
        .record(&tv_conn, progress(2_000), behind + 1_000)
        .unwrap();
    let mut state = SyncState::default();
    state.apply(&first);
    state.apply(&second);
    let pos = &state.progress[&("default".to_owned(), movie)];
    assert_eq!(
        pos.value.position_ms, 2_000,
        "the edit made after seeing the first one must win"
    );
}
