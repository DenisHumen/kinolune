// SPDX-License-Identifier: MPL-2.0
//! Hub journal in SQLite: the persistent twin of `pa_sync::proto::Journal`.
//!
//! Same semantics as the reference: ops in arrival order, `seq` from 1,
//! deduplicated by `op_id` (a duplicate keeps its first `seq`), payloads
//! stored opaque. The journal lives in its own file (`sync.sqlite3`), not in
//! the library database: it is hub state, not library state, and the library
//! schema and migrations are shared with the apps.
//!
//! SYNC-017 (ADR-0157 §1–2): the same file keeps the node logs
//! (`node_log`): every entry with its origin, gapless `seq` and hash chain.
//! They are loaded into a [`NodeLog`] at start (all of them are held in
//! memory: a household's ops are small). Ops that come without a log place
//! (devices of protocol 1, ops journaled before SYNC-017) go into the
//! hub's own log: the hub vouches for them. Schema 1 journals are migrated
//! on open: their ops, in `seq` order, become the hub's own log, the same
//! way on every start.
//!
//! SYNC-019 (ADR-0157 §6): the logs are compacted ([`SqliteJournal::compact`]).
//! `node_base` says where each log goes on, `node_kept` holds the entries
//! that won the compacted registers; ops that no log holds any more leave
//! the journal too, their `seq` stays a hole.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::panic::{AssertUnwindSafe, catch_unwind, resume_unwind};
use std::path::Path;

use pa_library::rusqlite::{self, Connection, OptionalExtension, params};
use pa_sync::OpId;
use pa_sync::cluster::Stability;
use pa_sync::nodelog::{
    Adopted, Adoption, BasePacer, Compacted, Digest, Entry, Head, Inserted, MAX_VECTOR_LEN,
    NodeLog, Range, Round, Stored, VersionVector,
};
use pa_sync::proto::{Cursor, MAX_PULL_LIMIT, Message, OpFrame, Payload, Pull, PullEnd};

/// Schema version in `PRAGMA user_version`.
const SCHEMA_VERSION: i64 = 4;

/// How long the ids of ops that left the journal are remembered
/// ([`SqliteJournal::is_forgotten`]): longer than an app stays open.
const REMEMBER_MS: i64 = 90 * 24 * 60 * 60 * 1000;

/// Key of [`SqliteJournal::forgotten_ms`] in `hub_meta`.
const FORGOTTEN: &str = "forgotten_ms";

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS hub_meta (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
) STRICT;
CREATE TABLE IF NOT EXISTS journal (
    seq         INTEGER PRIMARY KEY,
    op_id       TEXT NOT NULL UNIQUE,
    enc         TEXT NOT NULL,
    body        TEXT NOT NULL,
    received_ms INTEGER NOT NULL
) STRICT;
CREATE TABLE IF NOT EXISTS node_log (
    origin TEXT NOT NULL,
    seq    INTEGER NOT NULL,
    prev   TEXT NOT NULL,
    op_id  TEXT NOT NULL,
    enc    TEXT NOT NULL,
    body   TEXT NOT NULL,
    hash   TEXT NOT NULL,
    PRIMARY KEY (origin, seq)
) STRICT;
CREATE TABLE IF NOT EXISTS node_base (
    origin TEXT PRIMARY KEY,
    seq    INTEGER NOT NULL,
    hash   TEXT NOT NULL
) STRICT;
CREATE TABLE IF NOT EXISTS node_kept (
    origin TEXT NOT NULL,
    seq    INTEGER NOT NULL,
    prev   TEXT NOT NULL,
    op_id  TEXT NOT NULL,
    enc    TEXT NOT NULL,
    body   TEXT NOT NULL,
    hash   TEXT NOT NULL,
    round  INTEGER,
    PRIMARY KEY (origin, seq)
) STRICT;
CREATE TABLE IF NOT EXISTS node_round (
    round    INTEGER PRIMARY KEY,
    frontier TEXT NOT NULL,
    at_ms    INTEGER NOT NULL
) STRICT;
CREATE TABLE IF NOT EXISTS device_seen (
    device  TEXT PRIMARY KEY,
    seen_ms INTEGER NOT NULL
) STRICT;
CREATE TABLE IF NOT EXISTS op_gone (
    op_id   TEXT PRIMARY KEY,
    gone_ms INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
";

/// Error of the journal database.
#[derive(Debug, thiserror::Error)]
pub enum JournalError {
    #[error(transparent)]
    Sqlite(#[from] rusqlite::Error),
    /// The file was written by a newer server.
    #[error("sync journal schema {found} is newer than {SCHEMA_VERSION}")]
    TooNew { found: i64 },
    /// A stored id is not valid.
    #[error("corrupt sync journal: {0}")]
    Corrupt(&'static str),
}

/// The journal of this hub and its identity.
#[derive(Debug)]
pub struct SqliteJournal {
    conn: Connection,
    log: String,
    hub_id: String,
    head: u64,
    nodes: NodeLog,
}

impl SqliteJournal {
    /// Opens (creating if needed) the journal file.
    pub fn open(path: &Path) -> Result<Self, JournalError> {
        let conn = Connection::open(path)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        // A crash may lose the last ops but never corrupts the file; the
        // devices resend everything they did not see acked.
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        Self::init(conn)
    }

    /// An in-memory journal (tests).
    pub fn open_in_memory() -> Result<Self, JournalError> {
        Self::init(Connection::open_in_memory()?)
    }

    fn init(conn: Connection) -> Result<Self, JournalError> {
        let version: i64 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        if version > SCHEMA_VERSION {
            return Err(JournalError::TooNew { found: version });
        }
        conn.execute_batch(SCHEMA)?;
        conn.pragma_update(None, "user_version", SCHEMA_VERSION)?;
        let log = meta_or_insert(&conn, "log_id")?;
        let hub_id = meta_or_insert(&conn, "hub_id")?;
        for id in [&log, &hub_id] {
            if !pa_sync::hlc::is_valid_device_id(id) {
                return Err(JournalError::Corrupt("id"));
            }
        }
        let last: i64 = conn.query_row("SELECT coalesce(max(seq), 0) FROM journal", [], |r| {
            r.get(0)
        })?;
        // The last ops may have left the journal (SYNC-019).
        let head = conn
            .query_row("SELECT value FROM hub_meta WHERE key = 'head'", [], |r| {
                r.get::<_, String>(0)
            })
            .optional()?
            .and_then(|v| v.parse::<i64>().ok())
            .map_or(last, |h| h.max(last));
        let nodes = load_nodes(&conn, &hub_id)?;
        let mut journal = Self {
            conn,
            log,
            hub_id,
            head: u64::try_from(head).map_err(|_| JournalError::Corrupt("seq"))?,
            nodes,
        };
        if version < 2 && journal.nodes.is_empty() && journal.head > 0 {
            journal.migrate_to_node_log()?;
        }
        Ok(journal)
    }

    /// Schema 1 → 2: the journal's ops, in `seq` order, become the hub's
    /// own log.
    fn migrate_to_node_log(&mut self) -> Result<(), JournalError> {
        let frames = {
            let mut stmt = self
                .conn
                .prepare("SELECT op_id, enc, body FROM journal ORDER BY seq")?;
            let rows = stmt.query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                ))
            })?;
            let mut frames = Vec::new();
            for row in rows {
                let (op_id, enc, body) = row?;
                frames.push(OpFrame {
                    op_id: op_id
                        .parse::<OpId>()
                        .map_err(|_| JournalError::Corrupt("op id"))?,
                    seq: None,
                    log: None,
                    payload: Payload { enc, body },
                });
            }
            frames
        };
        let tx = self.conn.unchecked_transaction()?;
        for frame in &frames {
            let entry = self.nodes.append_frame(frame);
            store_entry(&tx, &entry)?;
        }
        tx.commit()?;
        Ok(())
    }

    /// The hub's version vector.
    pub fn vector(&self) -> VersionVector {
        self.nodes.vector().fit()
    }

    /// Whether `op_id` was here and compaction dropped it: an app that has
    /// been running since then may send it once more, and it must not
    /// bring back what was deleted.
    pub fn is_forgotten(&self, op_id: OpId) -> Result<bool, JournalError> {
        Ok(self
            .conn
            .prepare_cached("SELECT 1 FROM op_gone WHERE op_id = ?1")?
            .exists(params![op_id.to_string()])?)
    }

    /// Whether the journal holds `op_id`.
    pub fn contains(&self, op_id: OpId) -> Result<bool, JournalError> {
        Ok(self.seq_of(&op_id.to_string())?.is_some())
    }

    /// Runs `f` as one transaction. If it fails, nothing of it is kept, in
    /// the file or in memory: a node that hands out a `seq` it did not
    /// store would use it twice after a restart (SYNC-020, a full disk).
    /// A panic in `f` is a failure too, and goes on afterwards (BUG-419):
    /// the lock around the journal outlives it, and the next writer must
    /// not find an open transaction or numbers that were never stored.
    pub fn atomically<T>(
        &mut self,
        f: impl FnOnce(&mut Self) -> Result<T, JournalError>,
    ) -> Result<T, JournalError> {
        self.conn.execute_batch("BEGIN IMMEDIATE")?;
        let head = self.head;
        // Unwind safe: `undo` puts back everything `f` may have changed.
        match catch_unwind(AssertUnwindSafe(|| f(self))) {
            Ok(done) => {
                let done = done.and_then(|t| {
                    self.conn.execute_batch("COMMIT")?;
                    Ok(t)
                });
                if done.is_err() {
                    self.undo(head)?;
                }
                done
            }
            Err(panic) => {
                if let Err(e) = self.undo(head) {
                    tracing::error!(error = %e, "sync journal not read again after a panic");
                }
                resume_unwind(panic)
            }
        }
    }

    /// Back to the state before the transaction, which had `head`.
    fn undo(&mut self, head: u64) -> Result<(), JournalError> {
        if !self.conn.is_autocommit() {
            // SQLite rolls some errors back itself.
            let _ = self.conn.execute_batch("ROLLBACK");
        }
        self.head = head;
        self.nodes = load_nodes(&self.conn, &self.hub_id)?;
        Ok(())
    }

    /// Stores an op of this server: in its own log and in the journal.
    pub fn store_own(&mut self, frame: OpFrame, now_ms: i64) -> Result<OpFrame, JournalError> {
        self.atomically(|j| {
            let log = j.vouch(&frame)?.frame().log;
            let (seq, _) = j.append(&frame, now_ms)?;
            Ok(OpFrame {
                seq: Some(seq),
                log,
                ..frame
            })
        })
    }

    /// The logs, to read the state they materialise.
    pub fn nodes(&self) -> &NodeLog {
        &self.nodes
    }

    /// Stores the log entry a frame carries; `None` for a frame without
    /// one. Entries that are kept (gapless or waiting) are persisted.
    pub fn insert_entry(&mut self, frame: &OpFrame) -> Result<Option<Inserted>, JournalError> {
        let Some((entry, hash)) = Entry::from_frame(frame) else {
            return Ok(None);
        };
        let inserted = self.nodes.insert(entry.clone(), &hash);
        if matches!(inserted, Inserted::New { .. } | Inserted::Gap { .. }) {
            store_entry(&self.conn, &entry)?;
        }
        Ok(Some(inserted))
    }

    /// Appends an op without a log place to the hub's own log.
    pub fn vouch(&mut self, frame: &OpFrame) -> Result<Entry, JournalError> {
        let entry = self.nodes.append_frame(frame);
        store_entry(&self.conn, &entry)?;
        Ok(entry)
    }

    /// Everything a peer with vector `theirs` lacks, in the order to send
    /// it ([`NodeLog::catch_up`]).
    pub fn catch_up(&self, theirs: &VersionVector, pacer: &mut BasePacer) -> Vec<Message> {
        self.nodes.catch_up(theirs, pacer)
    }

    /// Whether the entry of `frame` was compacted here.
    pub fn is_compacted(&self, frame: &OpFrame) -> bool {
        frame
            .log
            .as_ref()
            .is_some_and(|l| l.oseq <= self.nodes.base(&l.origin))
    }

    /// Goes on from the base a peer sent ([`NodeLog::adopt`]). `None`
    /// if the base was not taken.
    pub fn adopt(&mut self, from: &Adoption) -> Result<Option<Adopted>, JournalError> {
        self.atomically(|j| {
            let Some(done) = j.nodes.adopt(from) else {
                return Ok(None);
            };
            j.store_compacted(&done.gone)?;
            j.forget_until(done.cleared.iter().map(|op| op.hlc.wall_ms).max())?;
            Ok(Some(done))
        })
    }

    /// Compacts what the cluster allows ([`NodeLog::compact`]).
    pub fn compact(
        &mut self,
        st: &Stability,
        cluster_ms: u64,
        devices_ms: u64,
    ) -> Result<Compacted, JournalError> {
        self.atomically(|j| {
            let done = j
                .nodes
                .compact(&st.stable, &st.frontier, cluster_ms, devices_ms);
            j.store_compacted(&done.gone)?;
            j.forget_until(Some(done.forgotten_ms))?;
            Ok(done)
        })
    }

    /// Time of the newest deletion that left the journal. Another member
    /// may still hold it, so a change made here goes after it (SYNC-020).
    pub fn forgotten_ms(&self) -> Result<u64, JournalError> {
        self.meta(FORGOTTEN)?.map_or(Ok(0), |ms| {
            ms.parse().map_err(|_| JournalError::Corrupt("forgotten"))
        })
    }

    fn forget_until(&self, at_ms: Option<u64>) -> Result<(), JournalError> {
        match at_ms {
            Some(ms) if ms > self.forgotten_ms()? => self.set_meta(FORGOTTEN, &ms.to_string()),
            _ => Ok(()),
        }
    }

    /// Writes the compacted part as the logs hold it now and drops `gone`
    /// from the journal. Within [`SqliteJournal::atomically`].
    fn store_compacted(&self, gone: &BTreeSet<OpId>) -> Result<(), JournalError> {
        let now_ms = super::now_ms();
        let int = |n: u64| i64::try_from(n).map_err(|_| JournalError::Corrupt("seq"));
        let now = self.nodes.stored();
        let tx = &self.conn;
        for (origin, head) in &now.heads {
            let changed = tx.execute(
                "INSERT INTO node_base (origin, seq, hash) VALUES (?1, ?2, ?3)
                 ON CONFLICT (origin) DO UPDATE SET seq = excluded.seq, hash = excluded.hash
                 WHERE seq <> excluded.seq",
                params![origin, int(head.seq)?, head.hash],
            )?;
            if changed > 0 {
                tx.execute(
                    "DELETE FROM node_log WHERE origin = ?1 AND seq <= ?2",
                    params![origin, int(head.seq)?],
                )?;
            }
        }
        let mut stored: HashMap<(String, i64), Option<i64>> = tx
            .prepare("SELECT origin, seq, round FROM node_kept")?
            .query_map([], |r| Ok(((r.get(0)?, r.get(1)?), r.get(2)?)))?
            .collect::<Result<_, _>>()?;
        for (e, round) in &now.kept {
            let round = round.map(int).transpose()?;
            if stored.remove(&(e.origin.clone(), int(e.seq)?)) == Some(round) {
                continue;
            }
            tx.prepare_cached(
                "INSERT OR REPLACE INTO node_kept
                 (origin, seq, prev, op_id, enc, body, hash, round)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            )?
            .execute(params![
                e.origin,
                int(e.seq)?,
                e.prev,
                e.op_id.to_string(),
                e.payload.enc,
                e.payload.body,
                e.hash(),
                round
            ])?;
        }
        for (origin, seq) in stored.into_keys() {
            tx.prepare_cached("DELETE FROM node_kept WHERE origin = ?1 AND seq = ?2")?
                .execute(params![origin, seq])?;
        }
        tx.execute("DELETE FROM node_round", [])?;
        for (id, round) in &now.rounds {
            tx.execute(
                "INSERT INTO node_round (round, frontier, at_ms) VALUES (?1, ?2, ?3)",
                params![
                    int(*id)?,
                    serde_json::to_string(&round.frontier).unwrap_or_default(),
                    int(round.at_ms)?
                ],
            )?;
        }
        for op_id in gone {
            tx.prepare_cached("DELETE FROM journal WHERE op_id = ?1")?
                .execute(params![op_id.to_string()])?;
            tx.prepare_cached("INSERT OR IGNORE INTO op_gone (op_id, gone_ms) VALUES (?1, ?2)")?
                .execute(params![op_id.to_string(), now_ms])?;
        }
        tx.execute(
            "DELETE FROM op_gone WHERE gone_ms < ?1",
            params![now_ms - REMEMBER_MS],
        )?;
        // The head must not go back when the last op leaves the journal.
        tx.execute(
            "INSERT INTO hub_meta (key, value) VALUES ('head', ?1)
             ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            params![self.head.to_string()],
        )?;
        Ok(())
    }

    /// `device` had received everything sent to it by `at_ms`.
    pub fn device_synced(&self, device: &str, at_ms: u64) -> Result<(), JournalError> {
        self.conn.execute(
            "INSERT INTO device_seen (device, seen_ms) VALUES (?1, ?2)
             ON CONFLICT (device) DO UPDATE SET seen_ms = max(seen_ms, excluded.seen_ms)",
            params![device, i64::try_from(at_ms).unwrap_or(i64::MAX)],
        )?;
        Ok(())
    }

    /// The time by which all of `devices` had synced; 0 if one never did,
    /// `u64::MAX` if there are none.
    pub fn devices_synced(&self, devices: &[String]) -> Result<u64, JournalError> {
        let mut all = u64::MAX;
        for device in devices {
            let seen: Option<i64> = self
                .conn
                .prepare_cached("SELECT seen_ms FROM device_seen WHERE device = ?1")?
                .query_row(params![device], |r| r.get(0))
                .optional()?;
            all = all.min(seen.and_then(|s| u64::try_from(s).ok()).unwrap_or(0));
        }
        Ok(all)
    }

    /// Held entries of a range.
    pub fn range(&self, range: &Range) -> Vec<Entry> {
        self.nodes.range(range)
    }

    /// Holes behind waiting entries.
    pub fn gaps(&self) -> Vec<Range> {
        self.nodes.gaps()
    }

    /// Digest of the state the logs materialise, and the entries of the
    /// partitions where `theirs` differs.
    pub fn digest_diff(&self, theirs: &Digest) -> (Digest, Vec<Entry>) {
        let mine = self.nodes.digest();
        let diff = mine.diff(theirs);
        let entries = self.nodes.entries_in(&diff);
        (mine, entries)
    }

    /// Stable `device_id` of this hub (sent in its `hello`).
    pub fn hub_id(&self) -> &str {
        &self.hub_id
    }

    /// The cursor after the last op.
    pub fn head(&self) -> Cursor {
        Cursor {
            log: self.log.clone(),
            seq: self.head,
        }
    }

    /// Stores an op frame. Returns its `seq` and whether it is new; a
    /// duplicate keeps its first `seq`, so the ack is the same.
    pub fn append(&mut self, frame: &OpFrame, now_ms: i64) -> Result<(u64, bool), JournalError> {
        let op_id = frame.op_id.to_string();
        if let Some(seq) = self.seq_of(&op_id)? {
            return Ok((seq, false));
        }
        let seq = self.head + 1;
        self.conn.execute(
            "INSERT INTO journal (seq, op_id, enc, body, received_ms) VALUES (?1, ?2, ?3, ?4, ?5)",
            params![
                i64::try_from(seq).map_err(|_| JournalError::Corrupt("seq"))?,
                op_id,
                frame.payload.enc,
                frame.payload.body,
                now_ms
            ],
        )?;
        self.head = seq;
        Ok((seq, true))
    }

    fn seq_of(&self, op_id: &str) -> Result<Option<u64>, JournalError> {
        let seq: Option<i64> = self
            .conn
            .query_row(
                "SELECT seq FROM journal WHERE op_id = ?1",
                params![op_id],
                |r| r.get(0),
            )
            .optional()?;
        seq.map(|s| u64::try_from(s).map_err(|_| JournalError::Corrupt("seq")))
            .transpose()
    }

    /// Answers a [`Pull`] like `pa_sync::proto::Journal::pull`: up to `limit`
    /// frames after the cursor (from the start for another journal) and the
    /// closing [`PullEnd`].
    pub fn pull(&self, pull: &Pull) -> Result<(Vec<OpFrame>, PullEnd), JournalError> {
        let after = match &pull.cursor {
            Some(c) if c.log == self.log => c.seq.min(self.head),
            _ => 0,
        };
        let limit = pull.limit.clamp(1, MAX_PULL_LIMIT);
        let mut stmt = self.conn.prepare_cached(
            "SELECT seq, op_id, enc, body FROM journal WHERE seq > ?1 ORDER BY seq LIMIT ?2",
        )?;
        let rows = stmt.query_map(
            params![i64::try_from(after).unwrap_or(i64::MAX), limit],
            |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, String>(3)?,
                ))
            },
        )?;
        let mut frames = Vec::new();
        for row in rows {
            let (seq, op_id, enc, body) = row?;
            frames.push(OpFrame {
                op_id: op_id
                    .parse::<OpId>()
                    .map_err(|_| JournalError::Corrupt("op id"))?,
                seq: Some(u64::try_from(seq).map_err(|_| JournalError::Corrupt("seq"))?),
                log: None,
                payload: Payload { enc, body },
            });
        }
        let seq = frames.last().and_then(|f| f.seq).unwrap_or(after);
        let end = PullEnd {
            cursor: Cursor {
                log: self.log.clone(),
                seq,
            },
            more: seq < self.head,
        };
        Ok((frames, end))
    }

    /// LIB-030: the stored ops received at `since_ms` or later, oldest
    /// first, each with when it was received (to apply them again after the
    /// library was rolled back).
    pub fn received_since(&self, since_ms: i64) -> Result<Vec<(OpFrame, i64)>, JournalError> {
        let mut stmt = self.conn.prepare(
            "SELECT seq, op_id, enc, body, received_ms FROM journal
             WHERE received_ms >= ?1 ORDER BY seq",
        )?;
        let rows = stmt.query_map(params![since_ms], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
                r.get::<_, i64>(4)?,
            ))
        })?;
        let mut frames = Vec::new();
        for row in rows {
            let (seq, op_id, enc, body, received_ms) = row?;
            frames.push((
                OpFrame {
                    op_id: op_id
                        .parse::<OpId>()
                        .map_err(|_| JournalError::Corrupt("op id"))?,
                    seq: Some(u64::try_from(seq).map_err(|_| JournalError::Corrupt("seq"))?),
                    log: None,
                    payload: Payload { enc, body },
                },
                received_ms,
            ));
        }
        Ok(frames)
    }

    /// A value of the hub's own state (`hub_meta`).
    pub fn meta(&self, key: &str) -> Result<Option<String>, JournalError> {
        Ok(self
            .conn
            .query_row(
                "SELECT value FROM hub_meta WHERE key = ?1",
                params![key],
                |r| r.get(0),
            )
            .optional()?)
    }

    /// Sets a value of the hub's own state (`hub_meta`).
    pub fn set_meta(&self, key: &str, value: &str) -> Result<(), JournalError> {
        self.conn.execute(
            "INSERT INTO hub_meta (key, value) VALUES (?1, ?2)
             ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            params![key, value],
        )?;
        Ok(())
    }

    /// [`SqliteJournal::set_meta`] that survives a power cut too: in WAL
    /// mode `synchronous=NORMAL` leaves a commit in the system's cache until
    /// the next checkpoint, hours later on a quiet server.
    pub fn set_meta_durably(&self, key: &str, value: &str) -> Result<(), JournalError> {
        self.conn.pragma_update(None, "synchronous", "FULL")?;
        let done = self.set_meta(key, value);
        self.conn.pragma_update(None, "synchronous", "NORMAL")?;
        done
    }

    /// Moves the WAL into the main file (on shutdown).
    pub fn checkpoint(&self) -> Result<(), JournalError> {
        self.conn
            .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))?;
        Ok(())
    }
}

fn store_entry(conn: &Connection, e: &Entry) -> Result<(), JournalError> {
    conn.execute(
        "INSERT OR IGNORE INTO node_log (origin, seq, prev, op_id, enc, body, hash)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        params![
            e.origin,
            i64::try_from(e.seq).map_err(|_| JournalError::Corrupt("seq"))?,
            e.prev,
            e.op_id.to_string(),
            e.payload.enc,
            e.payload.body,
            e.hash()
        ],
    )?;
    Ok(())
}

/// An entry and the compaction round it waits in.
type Row = (Entry, Option<u64>);

/// Rows of `sql` (origin, seq, prev, op_id, enc, body, hash, round) as
/// entries, and how many do not match their hash. The stored hash catches a
/// changed last entry too, which no later `prev` points at.
fn load_entries(conn: &Connection, sql: &str) -> Result<(Vec<Row>, usize), JournalError> {
    let mut stmt = conn.prepare(sql)?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, String>(3)?,
            r.get::<_, String>(4)?,
            r.get::<_, String>(5)?,
            r.get::<_, String>(6)?,
            r.get::<_, Option<i64>>(7)?,
        ))
    })?;
    let mut entries = Vec::new();
    let mut damaged = 0usize;
    for row in rows {
        let (origin, seq, prev, op_id, enc, body, hash, round) = row?;
        let entry = Entry {
            origin,
            seq: u64::try_from(seq).map_err(|_| JournalError::Corrupt("seq"))?,
            prev,
            op_id: op_id
                .parse::<OpId>()
                .map_err(|_| JournalError::Corrupt("op id"))?,
            payload: Payload { enc, body },
        };
        if entry.hash() == hash {
            entries.push((entry, round.and_then(|r| u64::try_from(r).ok())));
        } else {
            damaged += 1;
        }
    }
    Ok((entries, damaged))
}

/// The node logs of the file. Rows that do not chain any more (changed on
/// disk) are left out and fetched again from peers.
fn load_nodes(conn: &Connection, hub_id: &str) -> Result<NodeLog, JournalError> {
    let (entries, damaged) = load_entries(
        conn,
        "SELECT origin, seq, prev, op_id, enc, body, hash, NULL FROM node_log",
    )?;
    let (kept, damaged_kept) = load_entries(
        conn,
        "SELECT origin, seq, prev, op_id, enc, body, hash, round FROM node_kept",
    )?;
    let mut heads: BTreeMap<String, Head> = conn
        .prepare("SELECT origin, seq, hash FROM node_base")?
        .query_map([], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?, r.get(2)?))
        })?
        .map(|row| {
            let (origin, seq, hash) = row?;
            let seq = u64::try_from(seq).map_err(|_| JournalError::Corrupt("seq"))?;
            Ok((origin, Head { seq, hash }))
        })
        .collect::<Result<_, JournalError>>()?;
    if damaged_kept > 0 {
        // Without the base a member sends its own again, whole.
        heads.retain(|origin, _| origin == hub_id);
    }
    let rounds = conn
        .prepare("SELECT round, frontier, at_ms FROM node_round")?
        .query_map([], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, i64>(2)?,
            ))
        })?
        .filter_map(|row| match row {
            Ok((id, frontier, at_ms)) => Some(Ok((
                u64::try_from(id).ok()?,
                Round {
                    frontier: serde_json::from_str(&frontier).ok()?,
                    at_ms: u64::try_from(at_ms).ok()?,
                },
            ))),
            Err(e) => Some(Err(e)),
        })
        .collect::<Result<_, rusqlite::Error>>()?;
    let (nodes, refused) = NodeLog::restore_compacted(
        hub_id,
        Stored {
            heads,
            kept,
            rounds,
            entries: entries.into_iter().map(|(e, _)| e).collect(),
        },
    )
    .map_err(|_| JournalError::Corrupt("id"))?;
    let refused = refused + damaged + damaged_kept;
    let logs = nodes.vector().0.len();
    if logs > MAX_VECTOR_LEN {
        tracing::warn!(
            logs,
            limit = MAX_VECTOR_LEN,
            "sync: more node logs than a vector holds; the shortest are left out"
        );
    }
    if refused > 0 {
        tracing::warn!(
            refused,
            "sync: node log entries do not chain; fetched again"
        );
    }
    Ok(nodes)
}

/// Reads a meta value or stores a fresh UUID under `key`.
fn meta_or_insert(conn: &Connection, key: &str) -> Result<String, JournalError> {
    let fresh = uuid::Uuid::now_v7().to_string();
    conn.execute(
        "INSERT OR IGNORE INTO hub_meta (key, value) VALUES (?1, ?2)",
        params![key, fresh],
    )?;
    Ok(conn.query_row(
        "SELECT value FROM hub_meta WHERE key = ?1",
        params![key],
        |r| r.get(0),
    )?)
}

#[cfg(test)]
mod tests {
    use pa_sync::proto::Journal;

    use super::*;

    fn frame(n: u8) -> OpFrame {
        OpFrame {
            op_id: OpId(uuid::Uuid::from_bytes([n; 16])),
            seq: None,
            log: None,
            payload: Payload {
                enc: "secretbox.v1".to_owned(),
                body: format!("opaque-{n}"),
            },
        }
    }

    /// SYNC-020: what could not be stored (a full disk) is not held in
    /// memory either, so its place in the log is given out once only.
    #[test]
    fn a_failed_store_leaves_nothing_behind() {
        let own = |n: u64| {
            OpFrame::plain(&pa_sync::Op {
                op_id: OpId::new_v7(),
                hlc: pa_sync::Hlc {
                    wall_ms: 1_763_000_000_000 + n,
                    counter: 0,
                    device: "srv".into(),
                },
                aliases: Vec::new(),
                body: pa_sync::OpBody::Watched {
                    profile: "default".into(),
                    key: format!("tmdb:movie:{n}").parse().unwrap(),
                },
            })
            .unwrap()
        };
        let mut db = SqliteJournal::open_in_memory().unwrap();
        db.store_own(own(1), 0).unwrap();
        let (vector, head) = (db.vector(), db.head());
        // BUG-419: a panic, behind the lock the server holds.
        let shared = std::sync::Mutex::new(db);
        let panicked = catch_unwind(AssertUnwindSafe(|| {
            let mut db = shared.lock().unwrap();
            let _: Result<(), _> = db.atomically(|j| {
                let frame = own(4);
                j.vouch(&frame)?;
                j.append(&frame, 0)?;
                panic!("in the middle of a write")
            });
        }));
        assert!(panicked.is_err(), "the panic goes on");
        let mut db = shared
            .into_inner()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        assert_eq!((db.vector(), db.head()), (vector.clone(), head.clone()));
        assert_eq!(db.nodes().winners().count(), 1);
        let failed: Result<(), _> = db.atomically(|j| {
            let frame = own(2);
            j.vouch(&frame)?;
            j.append(&frame, 0)?;
            Err(JournalError::Corrupt("disk full"))
        });
        assert!(failed.is_err());
        assert_eq!((db.vector(), db.head()), (vector.clone(), head.clone()));
        assert_eq!(db.nodes().winners().count(), 1);
        let stored = db.store_own(own(3), 0).unwrap();
        assert_eq!(stored.seq, Some(head.seq + 1));
        let me = db.hub_id().to_owned();
        assert_eq!(db.vector().get(&me), vector.get(&me) + 1);
    }

    /// SYNC-020: the time of a deletion is known after the deletion is gone.
    #[test]
    fn a_dropped_deletion_leaves_its_time() {
        const AT: u64 = 1_763_000_000_000;
        let mut db = SqliteJournal::open_in_memory().unwrap();
        let unwatch = pa_sync::Op {
            op_id: OpId::new_v7(),
            hlc: pa_sync::Hlc {
                wall_ms: AT,
                counter: 0,
                device: "srv".into(),
            },
            aliases: Vec::new(),
            body: pa_sync::OpBody::Unwatch {
                profile: "default".into(),
                key: "tmdb:movie:1".parse().unwrap(),
            },
        };
        db.store_own(OpFrame::plain(&unwatch).unwrap(), 0).unwrap();
        let all = Stability {
            stable: db.vector(),
            frontier: db.vector(),
            ..Stability::default()
        };
        assert!(
            db.compact(&all, AT, u64::MAX)
                .unwrap()
                .tombstones
                .is_empty()
        );
        assert_eq!(db.forgotten_ms().unwrap(), 0);
        assert_eq!(db.compact(&all, AT, u64::MAX).unwrap().tombstones.len(), 1);
        assert_eq!(db.nodes().winners().count(), 0);
        assert_eq!(db.forgotten_ms().unwrap(), AT);
    }

    /// The SQLite journal answers exactly like the reference journal.
    #[test]
    fn matches_reference_journal() {
        let mut db = SqliteJournal::open_in_memory().unwrap();
        let mut reference = Journal::new(db.head().log).unwrap();
        for n in [1, 2, 3, 2, 4, 1, 5] {
            let f = frame(n);
            assert_eq!(db.append(&f, 0).unwrap(), reference.append(&f));
        }
        assert_eq!(db.head(), reference.head());
        let other = Cursor {
            log: "other-log".to_owned(),
            seq: 2,
        };
        let mine = |seq| Cursor {
            log: db.head().log,
            seq,
        };
        for cursor in [
            None,
            Some(other),
            Some(mine(0)),
            Some(mine(2)),
            Some(mine(5)),
            Some(mine(99)),
        ] {
            for limit in [1, 2, 10] {
                let pull = Pull {
                    cursor: cursor.clone(),
                    limit,
                };
                assert_eq!(db.pull(&pull).unwrap(), reference.pull(&pull), "{pull:?}");
            }
        }
    }

    #[test]
    fn survives_reopen() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("sync.sqlite3");
        let (head, hub) = {
            let mut db = SqliteJournal::open(&path).unwrap();
            db.append(&frame(1), 0).unwrap();
            db.append(&frame(2), 0).unwrap();
            db.checkpoint().unwrap();
            (db.head(), db.hub_id().to_owned())
        };
        let mut db = SqliteJournal::open(&path).unwrap();
        assert_eq!(db.head(), head);
        assert_eq!(db.hub_id(), hub);
        assert_eq!(db.append(&frame(1), 0).unwrap(), (1, false));
        assert_eq!(db.append(&frame(3), 0).unwrap(), (3, true));
    }

    /// SYNC-017: a schema-1 journal becomes the hub's own log on open, the
    /// same on every open; entries survive a restart; a row changed on
    /// disk is left out.
    #[test]
    fn schema_1_migrates_into_the_hubs_log_and_entries_persist() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("sync.sqlite3");
        {
            let mut db = SqliteJournal::open(&path).unwrap();
            for n in 1..=3 {
                db.append(&frame(n), 0).unwrap();
            }
            // Back to what a schema-1 server left.
            db.conn
                .execute_batch("DELETE FROM node_log; PRAGMA user_version = 1;")
                .unwrap();
        }
        let (hub, vector) = {
            let db = SqliteJournal::open(&path).unwrap();
            (db.hub_id().to_owned(), db.vector())
        };
        assert_eq!(vector.get(&hub), 3);
        let first = SqliteJournal::open(&path)
            .unwrap()
            .catch_up(&VersionVector::default(), &mut BasePacer::default());
        assert_eq!(first.len(), 3);
        assert!(matches!(&first[0], Message::Op(f) if f.op_id == frame(1).op_id));

        // An entry of another origin persists.
        let mut other = NodeLog::new("phone").unwrap();
        let e = other.append_frame(&frame(9));
        {
            let mut db = SqliteJournal::open(&path).unwrap();
            assert!(matches!(
                db.insert_entry(&e.frame()).unwrap(),
                Some(Inserted::New { .. })
            ));
        }
        let db = SqliteJournal::open(&path).unwrap();
        assert_eq!(db.vector().get("phone"), 1);
        // A damaged row is refused on the next open.
        db.conn
            .execute("UPDATE node_log SET body = 'x' WHERE origin = 'phone'", [])
            .unwrap();
        drop(db);
        let db = SqliteJournal::open(&path).unwrap();
        assert_eq!(db.vector().get("phone"), 0);
        assert_eq!(db.vector().get(&hub), 3);
    }
}
