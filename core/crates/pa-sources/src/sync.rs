// SPDX-License-Identifier: MPL-2.0
//! Sync of the source list between paired devices (SYNC-010, ADR-0074).
//!
//! A network source with [`SourceSync`] other than `Off` travels as
//! `source.upsert` ops of `pa-sync`: its settings as a JSON object
//! ([`SyncedConfig`]: kind, name, address, user name, options, toggles,
//! the sync mode) and, with [`SourceSync::WithPassword`], the password in
//! the E2E container of [`pa_sync::seal`], sealed with the family key for
//! the context `source:<sync id>`. Deleting a synced source sends
//! `source.delete`.
//!
//! The functions here work on a connection the caller holds (inside its
//! transaction) and a recorder that stamps and queues ops (the catalog's
//! `pa_sync::Replica`):
//!
//! - [`reconcile`] compares every synced source with what was last sent
//!   (`sources.sync_seen`) and records ops for the differences and for
//!   pending deletions. It runs after local edits and when sync starts, so
//!   sources added before pairing go out too, and after a key rotation
//!   (the password is sealed again with the new epoch).
//! - [`apply_remote`] writes an op of another device: last writer wins by
//!   `(hlc, op_id)` against `sources.sync_stamp` and the tombstones, a
//!   received password goes only into the [`SecretStore`] (the row gets a
//!   fresh `credential_ref`), never into SQLite or a log.
//!
//! A local source of the same kind and address that never synced is
//! adopted by an incoming upsert instead of being duplicated.
//!
//! The own Kinolune server (SRV-029, ADR-0262) goes to every device of the
//! family by itself, always without a secret: its session token works once,
//! and each device signs in with its own key
//! ([`crate::device_sign_in`]). Its sync id is made of the server and the
//! account, not at random. A device that has another account of that server
//! does not take the source: a child's tablet does not become the parent.
//!
//! Personal media (UI-025, `content_type = 'personal'`) never leaves the
//! device: it is not sent, ops of other devices do not touch it, and a
//! source that other devices already know leaves them with a
//! `source.delete` when it becomes personal (UI-034).

use std::collections::{HashMap, HashSet};
use std::sync::{Mutex, MutexGuard};

use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_secrets::{Backend, SecretError, SecretKey, SecretStore, SecretString};
use pa_sync::op::removal_mark;
use pa_sync::seal::{self, SealKey};
use pa_sync::{Hlc, Op, OpBody, OpId, Stamp};
use serde::{Deserialize, Serialize};

use crate::manager::{non_empty, options_json};
use crate::{
    Error, Result, Source, SourceKind, SourceManager, SourceOptions, SourceSync, SourceUpdate,
    address, now_ms,
};

/// Settings of a source in a `source.upsert` op. Never holds credentials.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SyncedConfig {
    /// `smb` or `webdav`.
    pub kind: String,
    pub name: String,
    /// Normalized URI without credentials.
    pub uri: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub username: Option<String>,
    #[serde(default)]
    pub options: SourceOptions,
    pub scan_into_library: bool,
    pub auto_scan: bool,
    pub enabled: bool,
    /// `settings` or `password` ([`SourceSync::as_str`]): the receiver
    /// syncs the source the same way, so its edits come back.
    pub sync: String,
}

impl SourceManager {
    /// Lets source `id`, just added and known to open, go to the other
    /// devices with its password (BUG-793). Not at creation: removing a
    /// source that syncs takes the share from the others too. For the same
    /// reason a second copy of a share stays here.
    ///
    /// # Errors
    ///
    /// As [`update`](Self::update).
    pub fn share_new(&self, id: i64) -> Result<Source> {
        let mark = |s: &Source| removal_mark(s.kind.as_str(), &s.uri, s.username.as_deref());
        let added = self.get(id)?;
        let own = mark(&added);
        if self.list()?.iter().any(|s| s.id != id && mark(s) == own) {
            return Ok(added);
        }
        self.update(
            id,
            SourceUpdate {
                sync: Some(SourceSync::WithPassword),
                ..SourceUpdate::default()
            },
        )
    }
}

/// What [`apply_remote`] did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Applied {
    /// Nothing: a duplicate, an older op, or not a source op.
    Unchanged,
    /// A source was added or changed.
    Changed,
    /// A source was deleted: the caller removes what was left without
    /// files (works, music) in the same transaction.
    Deleted,
}

/// The E2E context of the password of source `sync_id`.
pub fn seal_context(sync_id: &str) -> String {
    format!("source:{sync_id}")
}

#[derive(Serialize, Deserialize)]
struct StampJson {
    hlc: Hlc,
    op_id: OpId,
}

fn stamp_json(stamp: &Stamp) -> String {
    serde_json::to_string(&StampJson {
        hlc: stamp.0.clone(),
        op_id: stamp.1,
    })
    .unwrap_or_default()
}

pub(crate) fn parse_stamp(text: Option<String>) -> Option<Stamp> {
    let s: StampJson = serde_json::from_str(&text?).ok()?;
    Some((s.hlc, s.op_id))
}

/// A synced row as reconcile and apply see it.
struct Row {
    id: i64,
    sync_id: String,
    mode: SourceSync,
    config: SyncedConfig,
    credential_ref: Option<String>,
    stamp: Option<Stamp>,
    seen: Option<String>,
}

impl Row {
    fn is_kinolune(&self) -> bool {
        self.config.kind == SourceKind::Kinolune.as_str()
    }
}

/// Whether no source but `except` has `sync_id`. A deletion of it that was
/// not sent yet is forgotten: the source is back.
pub(crate) fn free_id(conn: &Connection, sync_id: &str, except: Option<i64>) -> Result<bool> {
    let taken = conn
        .prepare_cached("SELECT 1 FROM sources WHERE sync_id = ?1 AND id IS NOT ?2")?
        .exists(params![sync_id, except])?;
    if !taken {
        conn.execute(
            "DELETE FROM source_sync_tombstones WHERE sync_id = ?1 AND pending = 1",
            [sync_id],
        )?;
    }
    Ok(!taken)
}

/// Gives Kinolune source `id` the sync id of its server and account
/// (SRV-029). A source from before, with a random id, starts to sync now:
/// nobody could choose that then. After another account or certificate it is
/// a new source for the other devices; what they have stays theirs.
pub(crate) fn settle_id(conn: &Connection, id: i64) -> Result<()> {
    let row: Row = conn.query_row(
        &format!("SELECT {ROW_COLUMNS} FROM sources WHERE id = ?1"),
        [id],
        read_row,
    )?;
    let own = crate::device_sign_in::sync_id(
        &row.config.uri,
        row.config.username.as_deref(),
        &row.config.options,
    );
    if row.sync_id == own || !free_id(conn, &own, Some(id))? {
        return Ok(());
    }
    let settled = crate::device_sign_in::is_settled(&row.sync_id);
    let mode = if row.mode == SourceSync::Off && row.stamp.is_none() && !settled {
        SourceSync::Settings
    } else {
        row.mode
    };
    conn.execute(
        "UPDATE sources SET sync_id = ?2, sync_mode = ?3, sync_seen = NULL, sync_stamp = NULL
          WHERE id = ?1",
        params![id, own, mode.as_i64()],
    )?;
    Ok(())
}

/// [`settle_id`] for every Kinolune source.
fn settle_ids(conn: &Connection) -> Result<()> {
    let ids: Vec<i64> = conn
        .prepare("SELECT id FROM sources WHERE kind = 'kinolune' AND sync_id IS NOT NULL")?
        .query_map([], |r| r.get(0))?
        .collect::<std::result::Result<_, _>>()?;
    for id in ids {
        settle_id(conn, id)?;
    }
    Ok(())
}

const ROW_COLUMNS: &str = "id, sync_id, sync_mode, kind, name, uri, username, options_json, \
     scan_into_library, auto_scan, enabled, credential_ref, sync_stamp, sync_seen";

fn read_row(r: &pa_library::rusqlite::Row<'_>) -> pa_library::rusqlite::Result<Row> {
    let mode = SourceSync::from_i64(r.get(2)?);
    let options: String = r.get(7)?;
    Ok(Row {
        id: r.get(0)?,
        sync_id: r.get(1)?,
        mode,
        config: SyncedConfig {
            kind: r.get(3)?,
            name: r.get(4)?,
            uri: r.get(5)?,
            username: r.get(6)?,
            options: serde_json::from_str(&options).unwrap_or_default(),
            scan_into_library: r.get(8)?,
            auto_scan: r.get(9)?,
            enabled: r.get(10)?,
            sync: mode.as_str().to_owned(),
        },
        credential_ref: r.get(11)?,
        stamp: parse_stamp(r.get(12)?),
        seen: r.get(13)?,
    })
}

fn row_by_sync_id(conn: &Connection, sync_id: &str) -> Result<Option<Row>> {
    Ok(conn
        .query_row(
            &format!("SELECT {ROW_COLUMNS} FROM sources WHERE sync_id = ?1"),
            [sync_id],
            read_row,
        )
        .optional()?)
}

/// What a sent (or applied) op carried, as this device compares it: mode,
/// settings, the local key of the password and, when the password syncs,
/// the epoch it was sealed with. No secret in it.
fn seen_of(row: &Row, key: Option<&SealKey>) -> String {
    let config = serde_json::to_string(&row.config).unwrap_or_default();
    // The session of the own server stays here: a new one is no news.
    let cred = row
        .credential_ref
        .as_deref()
        .filter(|_| !row.is_kinolune())
        .unwrap_or("");
    let epoch = match (row.mode, row.credential_ref.is_some(), key) {
        // BUG-482: a newer form of the seal goes out once more, for the
        // devices that cannot open the older one.
        (SourceSync::WithPassword, true, Some(k)) => format!("{}/{}", k.epoch(), seal::FORM),
        _ => String::new(),
    };
    format!(
        "{}\u{1f}{config}\u{1f}{cred}\u{1f}{epoch}",
        row.mode.as_str()
    )
}

fn tombstone(conn: &Connection, sync_id: &str) -> Result<Option<(Option<Stamp>, bool)>> {
    Ok(conn
        .query_row(
            "SELECT stamp, pending FROM source_sync_tombstones WHERE sync_id = ?1",
            [sync_id],
            |r| Ok((parse_stamp(r.get(0)?), r.get::<_, bool>(1)?)),
        )
        .optional()?)
}

fn set_tombstone(conn: &Connection, sync_id: &str, stamp: &Stamp) -> Result<()> {
    conn.execute(
        "INSERT INTO source_sync_tombstones (sync_id, stamp, pending) VALUES (?1, ?2, 0)
         ON CONFLICT (sync_id) DO UPDATE SET stamp = excluded.stamp, pending = 0",
        params![sync_id, stamp_json(stamp)],
    )?;
    Ok(())
}

/// Records ops for every local change of a synced source not sent yet and
/// for pending deletions. `record` stamps an op, queues it in the outbox of
/// `conn` and returns its stamp. Returns the number of ops recorded.
///
/// With [`SourceSync::WithPassword`] the password is read from `secrets`
/// and sealed with `seal`; without a key (not paired) or a store, the op
/// carries no password and the receivers keep theirs.
///
/// The keychain may take seconds to answer: hand over a [`Later`], so that
/// the transaction does not hold up anyone meanwhile.
pub fn reconcile(
    conn: &Connection,
    secrets: Option<&dyn SecretStore>,
    seal: Option<&SealKey>,
    record: &mut dyn FnMut(&Connection, OpBody) -> std::result::Result<Stamp, pa_sync::Error>,
) -> Result<usize> {
    let mut rec = |conn: &Connection, body: OpBody| {
        record(conn, body).map_err(|e| Error::Invalid(format!("sync: {e}")))
    };
    let mut recorded = 0;
    crate::sync_leave::renew_left(conn)?;
    settle_ids(conn)?;
    for row in synced_rows(conn)? {
        let seen = seen_of(&row, seal);
        if row.seen.as_deref() == Some(seen.as_str()) {
            continue;
        }
        let secret = match (row.mode, &row.credential_ref, secrets, seal) {
            // Never the session of the own server.
            _ if row.is_kinolune() => None,
            (SourceSync::WithPassword, Some(cred), Some(store), Some(key)) => {
                match store.get(&SecretKey::new(cred.clone())?)? {
                    Some(password) => Some(
                        seal::seal(
                            key,
                            &seal_context(&row.sync_id),
                            password.expose().as_bytes(),
                        )
                        .map_err(|e| Error::Invalid(format!("seal: {e}")))?,
                    ),
                    None => None,
                }
            }
            _ => None,
        };
        let body = OpBody::SourceUpsert {
            source: row.sync_id.clone(),
            config: crate::sync_leave::with_added(
                conn,
                row.id,
                serde_json::to_string(&row.config)
                    .map_err(|e| Error::Invalid(format!("config: {e}")))?,
            )?,
            secret,
        };
        let stamp = rec(conn, body)?;
        conn.execute(
            "UPDATE sources SET sync_seen = ?2, sync_stamp = ?3 WHERE id = ?1",
            params![row.id, seen, stamp_json(&stamp)],
        )?;
        recorded += 1;
    }
    // UI-034: a source the other devices know (sent or received) that
    // became personal media leaves them, as if it was deleted here; it is
    // not sent again while it stays personal. It goes out again, as new,
    // if it stops being personal.
    conn.execute(
        "INSERT INTO source_sync_tombstones (sync_id, stamp, pending)
         SELECT sync_id, NULL, 1 FROM sources
          WHERE content_type = 'personal' AND sync_id IS NOT NULL
            AND (sync_seen IS NOT NULL OR sync_stamp IS NOT NULL)
         ON CONFLICT (sync_id) DO UPDATE SET stamp = NULL, pending = 1",
        [],
    )?;
    conn.execute(
        "UPDATE sources SET sync_seen = NULL, sync_stamp = NULL
          WHERE content_type = 'personal' AND (sync_seen IS NOT NULL OR sync_stamp IS NOT NULL)",
        [],
    )?;
    let pending: Vec<String> = {
        let mut stmt =
            conn.prepare("SELECT sync_id FROM source_sync_tombstones WHERE pending = 1")?;
        stmt.query_map([], |r| r.get(0))?
            .collect::<std::result::Result<_, _>>()?
    };
    for sync_id in pending {
        let body = OpBody::SourceDelete {
            source: sync_id.clone(),
            mark: crate::sync_leave::mark_of(conn, &sync_id)?,
        };
        let stamp = rec(conn, body)?;
        set_tombstone(conn, &sync_id, &stamp)?;
        recorded += 1;
    }
    Ok(recorded)
}

/// The sources that sync.
fn synced_rows(conn: &Connection) -> Result<Vec<Row>> {
    let mut stmt = conn.prepare(&format!(
        "SELECT {ROW_COLUMNS} FROM sources
          WHERE sync_mode > 0 AND sync_id IS NOT NULL AND kind IN ('smb', 'webdav', 'subsonic', 'kinolune')
            -- UI-025: personal media never leaves the device.
            AND content_type <> 'personal'"
    ))?;
    Ok(stmt
        .query_map([], read_row)?
        .collect::<std::result::Result<_, _>>()?)
}

/// The passwords [`reconcile`] is about to send: read them before, without
/// any lock ([`Later::read`]). With `all` also those already sent.
pub fn passwords_due(
    conn: &Connection,
    seal: Option<&SealKey>,
    all: bool,
) -> Result<Vec<SecretKey>> {
    let mut keys = Vec::new();
    for row in synced_rows(conn)? {
        let due = all || row.seen.as_deref() != Some(seen_of(&row, seal).as_str());
        if let (true, SourceSync::WithPassword, Some(_), Some(cred)) =
            (due, row.mode, seal, &row.credential_ref)
        {
            keys.push(SecretKey::new(cred.clone())?);
        }
    }
    Ok(keys)
}

/// A secret store for use under the lock of the library (BUG-412, BUG-735).
/// It never asks the real one there: the keychain of a phone answers on the
/// interface thread, which may be waiting for that very lock.
///
/// A password it does not hold and one that is not saved yet give an error,
/// so the transaction is rolled back. [`Later::settle`] then does what was
/// asked, without locks, and the same work runs again. What is deleted goes
/// in [`Later::finish`], after the commit.
#[derive(Debug)]
pub struct Later<'a> {
    store: &'a dyn SecretStore,
    state: Mutex<LaterState>,
}

#[derive(Debug, Default)]
struct LaterState {
    read: HashMap<String, Option<SecretString>>,
    saved: HashSet<String>,
    ask: Vec<SecretKey>,
    save: Vec<(SecretKey, SecretString)>,
    used: HashSet<String>,
    delete: Vec<SecretKey>,
}

impl<'a> Later<'a> {
    /// Nothing is read yet.
    pub fn new(store: &'a dyn SecretStore) -> Self {
        Self {
            store,
            state: Mutex::default(),
        }
    }

    fn state(&self) -> MutexGuard<'_, LaterState> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Reads `keys` now. Call it without locks.
    pub fn read(&self, keys: Vec<SecretKey>) -> Result<()> {
        for key in keys {
            let password = self.store.get(&key)?;
            self.state().read.insert(key.as_str().to_owned(), password);
        }
        Ok(())
    }

    /// Does what the last run asked for; `false` if it asked for nothing.
    /// Call it without locks, then run again.
    pub fn settle(&self) -> Result<bool> {
        let (ask, save) = {
            let mut s = self.state();
            s.used.clear();
            s.delete.clear();
            (std::mem::take(&mut s.ask), std::mem::take(&mut s.save))
        };
        let asked = !ask.is_empty() || !save.is_empty();
        self.read(ask)?;
        for (key, password) in save {
            self.store.set(&key, &password)?;
            self.state().saved.insert(key.as_str().to_owned());
        }
        Ok(asked)
    }

    /// The end, without locks: deletes what the work that was `done` let go,
    /// and what was saved for nothing. A failure leaves an orphan.
    pub fn finish(self, done: bool) {
        let mut s = self.state.into_inner().unwrap_or_else(|e| e.into_inner());
        if !done {
            s.used.clear();
            s.delete.clear();
        }
        let unused = s.saved.iter().filter(|k| !s.used.contains(*k));
        let unused = unused.filter_map(|k| SecretKey::new(k.clone()).ok());
        for key in s.delete.iter().cloned().chain(unused) {
            let _ = self.store.delete(&key);
        }
    }
}

fn not_now() -> SecretError {
    SecretError::Unavailable("not under the lock of the library".into())
}

impl SecretStore for Later<'_> {
    fn get(&self, key: &SecretKey) -> std::result::Result<Option<SecretString>, SecretError> {
        let mut s = self.state();
        if let Some(password) = s.read.get(key.as_str()) {
            return Ok(password.clone());
        }
        s.ask.push(key.clone());
        Err(not_now())
    }

    fn set(&self, key: &SecretKey, value: &SecretString) -> std::result::Result<(), SecretError> {
        let mut s = self.state();
        if s.saved.contains(key.as_str()) {
            s.used.insert(key.as_str().to_owned());
            return Ok(());
        }
        s.save.push((key.clone(), value.clone()));
        Err(not_now())
    }

    fn delete(&self, key: &SecretKey) -> std::result::Result<bool, SecretError> {
        self.state().delete.push(key.clone());
        Ok(true)
    }

    fn backend(&self) -> Backend {
        self.store.backend()
    }
}

/// Forgets what was sent (the device left its family): after the next
/// pairing every synced source goes out again. Pending deletions are
/// dropped, nobody is left to tell.
pub fn reset(conn: &Connection) -> Result<()> {
    conn.execute(
        "UPDATE sources SET sync_seen = NULL, sync_stamp = NULL WHERE sync_seen IS NOT NULL
            OR sync_stamp IS NOT NULL",
        [],
    )?;
    conn.execute("DELETE FROM source_sync_tombstones", [])?;
    crate::sync_leave::reset(conn)
}

/// Checks a received config the way [`crate::SourceManager::create`] checks
/// input, and returns it normalized.
fn checked(config: &str) -> Result<(SourceKind, SyncedConfig, SourceSync)> {
    let mut c: SyncedConfig =
        serde_json::from_str(config).map_err(|e| Error::Invalid(format!("config: {e}")))?;
    let kind: SourceKind = c.kind.parse()?;
    if !kind.is_network() {
        return Err(Error::Invalid(format!("a {kind} source does not sync")));
    }
    let sync: SourceSync = c.sync.parse()?;
    if sync == SourceSync::Off {
        return Err(Error::Invalid("a synced source with sync off".into()));
    }
    c.name = non_empty(&c.name, "name")?;
    c.uri = address::normalize(kind, &c.uri)?;
    c.username = c
        .username
        .map(|u| u.trim().to_owned())
        .filter(|u| !u.is_empty());
    options_json(&c.options)?;
    Ok((kind, c, sync))
}

/// Writes a `source.upsert` or `source.delete` of another device into the
/// library of `conn` (call it inside a transaction). A password in the op
/// is opened with `seal` and stored in `secrets` only; if it cannot be
/// opened (another key epoch, no key) the source keeps its local password,
/// unless the op moves it to another address or account (BUG-040): then
/// the local password is dropped and the source asks for one.
/// Other ops give [`Applied::Unchanged`].
pub fn apply_remote(
    conn: &Connection,
    secrets: Option<&dyn SecretStore>,
    seal: Option<&SealKey>,
    op: &Op,
) -> Result<Applied> {
    let stamp: Stamp = (op.hlc.clone(), op.op_id);
    match &op.body {
        OpBody::SourceUpsert {
            source,
            config,
            secret,
        } => upsert(
            conn,
            secrets,
            seal,
            source,
            config,
            secret.as_deref(),
            &stamp,
        ),
        OpBody::SourceDelete { source, mark } => {
            // Before the source goes: afterwards its own address is there.
            let known = match mark {
                Some(_) => None,
                None => crate::sync_leave::known_mark(conn, source)?,
            };
            let applied = delete(conn, secrets, source, &stamp)?;
            // Without a mark only the id went, or an older sender told it.
            crate::sync_leave::keep_mark(conn, source, mark.as_deref().or(known.as_deref()))?;
            let Some(mark) = mark else {
                return Ok(applied);
            };
            let left = crate::sync_leave::left_here(conn, source, mark, &stamp)?;
            Ok(match applied {
                Applied::Unchanged if left => Applied::Changed,
                applied => applied,
            })
        }
        _ => Ok(Applied::Unchanged),
    }
}

/// `true` if source `sync_id` is personal media here (UI-025): it never
/// syncs.
fn is_personal(conn: &Connection, sync_id: &str) -> Result<bool> {
    Ok(conn
        .prepare_cached("SELECT 1 FROM sources WHERE sync_id = ?1 AND content_type = 'personal'")?
        .exists([sync_id])?)
}

/// The source of the server of `c` on this device: its id and account.
fn same_server(conn: &Connection, c: &SyncedConfig) -> Result<Option<(i64, Option<String>)>> {
    let mut stmt = conn.prepare(&format!(
        "SELECT {ROW_COLUMNS} FROM sources WHERE kind = 'kinolune' AND sync_id IS NOT NULL"
    ))?;
    for row in stmt.query_map([], read_row)? {
        let row = row?;
        let have = row.config;
        let same = have.uri == c.uri
            || (have.options.tls_pin.is_some()
                && have.options.tls_pin.as_deref().map(str::to_lowercase)
                    == c.options.tls_pin.as_deref().map(str::to_lowercase));
        if same {
            return Ok(Some((row.id, have.username)));
        }
    }
    Ok(None)
}

fn newer(stamp: &Stamp, than: Option<&Stamp>) -> bool {
    than.is_none_or(|t| stamp > t)
}

/// An op older than what this device has. Only remote access of the own
/// server takes something from it: a choice made on the other device before
/// this one wrote something else (SRV-029). Then it goes out again.
fn merge_older(conn: &Connection, row: &Row, config: &str) -> Result<Applied> {
    if !row.is_kinolune() {
        return Ok(Applied::Unchanged);
    }
    let (_, theirs, _) = checked(config)?;
    let (mine, theirs) = (&row.config.options.remote, theirs.options.remote);
    let Some(theirs) = theirs else {
        return Ok(Applied::Unchanged);
    };
    let both = theirs.merge(&mine.clone().unwrap_or_default());
    if mine.as_ref() == Some(&both) {
        return Ok(Applied::Unchanged);
    }
    let mut options = row.config.options.clone();
    options.remote = Some(both);
    conn.execute(
        "UPDATE sources SET options_json = ?2, sync_seen = NULL, updated_at_ms = ?3 WHERE id = ?1",
        params![row.id, options_json(&options)?, now_ms()],
    )?;
    Ok(Applied::Changed)
}

/// BUG-793: the op this source came with, now with the password. A shared
/// folder carries the op without it and may be faster than the other ways.
/// Only the very same op: an older one may bring an outdated password.
fn take_late_password(
    conn: &Connection,
    secrets: Option<&dyn SecretStore>,
    seal: Option<&SealKey>,
    row: &Row,
    config: &str,
    secret: Option<&str>,
    stamp: &Stamp,
) -> Result<bool> {
    let (Some(store), Some(key), Some(sealed)) = (secrets, seal, secret) else {
        return Ok(false);
    };
    if row.is_kinolune()
        || row.credential_ref.is_some()
        || row.mode != SourceSync::WithPassword
        || row.stamp.as_ref() != Some(stamp)
    {
        return Ok(false);
    }
    // BUG-040: the password belongs to the address and the account.
    let (_, c, _) = checked(config)?;
    if c.uri != row.config.uri || c.username != row.config.username {
        return Ok(false);
    }
    let password = seal::open(key, &seal_context(&row.sync_id), sealed)
        .ok()
        .and_then(|bytes| String::from_utf8(bytes.to_vec()).ok())
        .filter(|p| !p.is_empty());
    let Some(password) = password else {
        return Ok(false);
    };
    let cred = SecretKey::source_password(&stamp.1.0.simple().to_string())?;
    store.set(&cred, &SecretString::new(password))?;
    conn.execute(
        "UPDATE sources SET credential_ref = ?2, updated_at_ms = ?3 WHERE id = ?1",
        params![row.id, cred.as_str(), now_ms()],
    )?;
    // Not sent back, unless a change made here still has to go out.
    if row.seen.as_deref() == Some(seen_of(row, seal).as_str()) {
        let applied = row_by_sync_id(conn, &row.sync_id)?.ok_or(Error::NotFound(row.id))?;
        conn.execute(
            "UPDATE sources SET sync_seen = ?2 WHERE id = ?1",
            params![row.id, seen_of(&applied, seal)],
        )?;
    }
    Ok(true)
}

fn upsert(
    conn: &Connection,
    secrets: Option<&dyn SecretStore>,
    seal: Option<&SealKey>,
    sync_id: &str,
    config: &str,
    secret: Option<&str>,
    stamp: &Stamp,
) -> Result<Applied> {
    // UI-034: personal media never takes ops of other devices: neither the
    // source itself nor a share it covers.
    if is_personal(conn, sync_id)? {
        return Ok(Applied::Unchanged);
    }
    let mut row = row_by_sync_id(conn, sync_id)?;
    if let Some(r) = &row {
        if !newer(stamp, r.stamp.as_ref()) {
            if take_late_password(conn, secrets, seal, r, config, secret, stamp)? {
                return Ok(Applied::Changed);
            }
            return merge_older(conn, r, config);
        }
    } else if let Some((tomb, pending)) = tombstone(conn, sync_id)? {
        // Deleted here and not sent yet: that delete is newer than anything
        // already in flight.
        if pending || !newer(stamp, tomb.as_ref()) {
            return Ok(Applied::Unchanged);
        }
    }
    let (kind, mut c, mode) = checked(config)?;
    let kinolune = kind == SourceKind::Kinolune;
    let mut new_certificate = false;
    if kinolune {
        // The id names the server and the account: an op cannot move a
        // session to another server under the old id.
        if crate::device_sign_in::sync_id(&c.uri, c.username.as_deref(), &c.options) != sync_id {
            return Err(Error::Invalid("a server under the id of another".into()));
        }
        if row.is_none() {
            // Not in family with the other devices when it was added here.
            settle_ids(conn)?;
            row = row_by_sync_id(conn, sync_id)?;
        }
        if row.is_none()
            && let Some((id, username)) = same_server(conn, &c)?
        {
            let name = |n: &Option<String>| n.as_deref().unwrap_or_default().to_lowercase();
            if name(&username) != name(&c.username) {
                // Another account of this server is signed in here.
                return Ok(Applied::Unchanged);
            }
            // The same account, the server has a new certificate: the
            // session was not given to that one.
            new_certificate = true;
            conn.execute(
                "UPDATE sources SET sync_id = ?2 WHERE id = ?1",
                params![id, sync_id],
            )?;
            row = row_by_sync_id(conn, sync_id)?;
        }
    }
    if row.is_none() && !kinolune {
        let personal: bool = conn
            .prepare_cached(
                "SELECT 1 FROM sources WHERE kind = ?1 AND uri = ?2 AND content_type = 'personal'",
            )?
            .exists(params![kind.as_str(), c.uri])?;
        if personal {
            // The same share is personal media here: adding it again would
            // put its files into the main library.
            return Ok(Applied::Unchanged);
        }
        // The same share added by hand before pairing: adopt it.
        let adopted: Option<i64> = conn
            .query_row(
                "SELECT id FROM sources WHERE kind = ?1 AND uri = ?2 AND sync_stamp IS NULL
                   ORDER BY id LIMIT 1",
                params![kind.as_str(), c.uri],
                |r| r.get(0),
            )
            .optional()?;
        if let Some(id) = adopted {
            conn.execute(
                "UPDATE sources SET sync_id = ?2 WHERE id = ?1",
                params![id, sync_id],
            )?;
            row = row_by_sync_id(conn, sync_id)?;
        }
    }
    if row.is_none() {
        use crate::sync_leave::{SameShare, refused_here, same_share};
        if refused_here(conn, sync_id, &c, config)? {
            return Ok(Applied::Unchanged);
        }
        match same_share(conn, sync_id, &c, stamp)? {
            SameShare::No => {}
            SameShare::Ours => return Ok(Applied::Unchanged),
            SameShare::TheirsKeptSettings => return Ok(Applied::Changed),
            SameShare::Theirs => row = row_by_sync_id(conn, sync_id)?,
        }
    }

    // SRV-029: remote access is merged, not replaced.
    let mut merged = false;
    if kinolune && let Some(mine) = row.as_ref().and_then(|r| r.config.options.remote.as_ref()) {
        let theirs = c.options.remote.clone().unwrap_or_default();
        let both = mine.merge(&theirs);
        merged = both != theirs;
        c.options.remote = Some(both);
    }

    // The password, opened only on this device and stored only in its
    // secret store under a fresh key.
    let password: Option<SecretString> = match (secret.filter(|_| !kinolune), seal) {
        (Some(sealed), Some(key)) => {
            match seal::open(key, &seal_context(sync_id), sealed) {
                Ok(bytes) => Some(SecretString::new(
                    String::from_utf8(bytes.to_vec())
                        .map_err(|_| Error::Invalid("sealed password is not UTF-8".into()))?,
                )),
                // Another epoch or a broken container: keep the local one.
                Err(_) => None,
            }
        }
        _ => None,
    };
    let old_cred = row.as_ref().and_then(|r| r.credential_ref.clone());
    let (cred, new_secret) = match (&password, secrets) {
        // The key comes from the op: the same one when the work runs again
        // ([`Later`]).
        (Some(p), Some(_)) if !p.is_empty() => {
            let key = SecretKey::source_password(&stamp.1.0.simple().to_string())?;
            (Some(key), Some(p))
        }
        _ => (None, None),
    };
    // BUG-040: the local password belongs to the address and the account
    // it was typed for. An op that moves the source elsewhere without a
    // password of its own does not take it along: the source asks for it
    // again, and the password never goes to an address the user did not
    // confirm on this device.
    // The own server keeps its session at a new address: the certificate is
    // the same (it is part of the id), another machine cannot take it.
    let moved = if kinolune {
        new_certificate
    } else {
        row.as_ref()
            .is_some_and(|r| r.config.uri != c.uri || r.config.username != c.username)
    };
    let dropped = if moved && cred.is_none() {
        old_cred.clone()
    } else {
        None
    };
    let credential_ref = cred
        .as_ref()
        .map(|k| k.as_str().to_owned())
        .or(old_cred.clone().filter(|_| dropped.is_none()));
    let options = options_json(&c.options)?;
    let now = now_ms();
    let id = match &row {
        Some(r) => {
            conn.execute(
                "UPDATE sources SET name = ?2, uri = ?3, username = ?4, credential_ref = ?5,
                     options_json = ?6, scan_into_library = ?7, auto_scan = ?8, enabled = ?9,
                     sync_mode = ?10, updated_at_ms = ?11
                 WHERE id = ?1",
                params![
                    r.id,
                    c.name,
                    c.uri,
                    c.username,
                    credential_ref,
                    options,
                    c.scan_into_library,
                    c.auto_scan,
                    c.enabled,
                    mode.as_i64(),
                    now,
                ],
            )?;
            if r.config.scan_into_library && !c.scan_into_library {
                pa_library::nested_sources::leave_library(conn, r.id, now)?;
            }
            r.id
        }
        None => {
            conn.execute(
                "INSERT INTO sources (kind, name, uri, username, credential_ref, options_json,
                     scan_into_library, auto_scan, enabled, position, created_at_ms,
                     updated_at_ms, sync_id, sync_mode)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9,
                     (SELECT ifnull(max(position), 0) + 1 FROM sources), ?10, ?10, ?11, ?12)",
                params![
                    kind.as_str(),
                    c.name,
                    c.uri,
                    c.username,
                    credential_ref,
                    options,
                    c.scan_into_library,
                    c.auto_scan,
                    c.enabled,
                    now,
                    sync_id,
                    mode.as_i64(),
                ],
            )?;
            conn.last_insert_rowid()
        }
    };
    if let (Some(key), Some(p), Some(store)) = (&cred, new_secret, secrets) {
        store.set(key, p)?;
        if let Some(old) = old_cred.filter(|old| old != key.as_str()) {
            // The row no longer points at it; a failure leaves an orphan.
            let _ = SecretKey::new(old).map(|k| store.delete(&k));
        }
    }
    if let (Some(old), Some(store)) = (dropped, secrets) {
        // Moved without a password: the old one is no longer used.
        let _ = SecretKey::new(old).map(|k| store.delete(&k));
    }
    conn.execute(
        "DELETE FROM source_sync_tombstones WHERE sync_id = ?1",
        [sync_id],
    )?;
    crate::sync_leave::taken(conn, id, config)?;
    // Mark it as seen in the form this device compares, so reconcile does
    // not send it back.
    let applied = row_by_sync_id(conn, sync_id)?.ok_or(Error::NotFound(id))?;
    // Except what this device added: the others do not know it yet.
    let seen = (!merged).then(|| seen_of(&applied, seal));
    conn.execute(
        "UPDATE sources SET sync_seen = ?2, sync_stamp = ?3 WHERE id = ?1",
        params![id, seen, stamp_json(stamp)],
    )?;
    Ok(Applied::Changed)
}

fn delete(
    conn: &Connection,
    secrets: Option<&dyn SecretStore>,
    sync_id: &str,
    stamp: &Stamp,
) -> Result<Applied> {
    if let Some((tomb, pending)) = tombstone(conn, sync_id)?
        && !pending
        && !newer(stamp, tomb.as_ref())
    {
        return Ok(Applied::Unchanged);
    }
    if is_personal(conn, sync_id)? {
        // UI-034: deleted on another device, but personal media here.
        return Ok(Applied::Unchanged);
    }
    let row = row_by_sync_id(conn, sync_id)?;
    let applied = match &row {
        Some(r) if newer(stamp, r.stamp.as_ref()) => {
            pa_library::same_files::keep_choices(conn, r.id)?;
            conn.execute("DELETE FROM sources WHERE id = ?1", [r.id])?;
            if let (Some(cred), Some(store)) = (&r.credential_ref, secrets) {
                let _ = SecretKey::new(cred.clone()).map(|k| store.delete(&k));
            }
            Applied::Deleted
        }
        Some(_) => return Ok(Applied::Unchanged),
        None => Applied::Unchanged,
    };
    // Also replaces the pending tombstone the delete trigger just wrote.
    set_tombstone(conn, sync_id, stamp)?;
    Ok(applied)
}
