// SPDX-License-Identifier: MPL-2.0
//! `SyncBackend`: one interface for delivering the op journal (SUB-004,
//! ADR-0136 §2).
//!
//! The ops themselves, their order (HLC) and their merge (LWW,
//! [`crate::Replica`]) are the same whatever carries them. A backend only
//! moves them between the devices of one family:
//!
//! - [`SyncBackend::send`] hands it this device's ops;
//! - [`SyncBackend::receive`] gives every op of the other devices that
//!   arrived since the [`Cursors`] to `apply`, and moves the cursors on;
//! - [`SyncBackend::status`] is what the app shows about this path.
//!
//! Implementations:
//!
//! | Backend | Where | Free | Cursors |
//! |---|---|---|---|
//! | [`FolderBackend`] | journals in a shared folder (SYNC-007, ADR-0129) | yes | per journal, kept by the caller |
//! | `lan::LanBackend` (feature `lan`) | LAN P2P (SYNC-006) | yes | not used: the hub acks, the node pulls what it lacks |
//! | [`MemoryHub`] / [`MemoryBackend`] | one process (tests, a reference for new backends) | — | per device, an index |
//! | [`CloudBackend`] | our cloud, E2E (SUB-012) | Kinolune+ | those of the transport inside |
//!
//! Free backends never ask `Entitlements` (ADR-0136 §2 rule 2). Only
//! [`CloudBackend`] does, on every call, so a subscription that ends stops
//! the cloud at once and nothing else.

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex, PoisonError};

use pa_runtime::{Entitlements, Feature};
use pa_vfs::ErrorKind;

pub use crate::folder::{Cursor, Cursors};
use crate::folder::{Folder, FolderError, ReadReport, Written};
use crate::{Op, OpId};

/// `status().error` and [`BackendError::code`]: stable codes for the UI.
pub mod codes {
    /// The path cannot be reached now (no connection, folder away).
    pub const UNAVAILABLE: &str = "unavailable";
    /// The share or the account refused.
    pub const DENIED: &str = "denied";
    /// No space left.
    pub const FULL: &str = "full";
    /// No family keys: ops are neither sent nor read (BUG-040).
    pub const UNPAIRED: &str = "unpaired";
    /// The path needs Kinolune+ and `Entitlements` does not allow it.
    pub const NOT_ENTITLED: &str = "not_entitled";
    /// Anything else.
    pub const OTHER: &str = "other";
}

/// Which way the journal goes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum BackendKind {
    /// LAN P2P between the family's devices (SYNC-006).
    Lan,
    /// Journals in a shared folder of a source (SYNC-007).
    Folder,
    /// Our cloud, end-to-end encrypted (SUB-012, Kinolune+).
    Cloud,
    /// In one process (tests).
    Memory,
}

impl BackendKind {
    /// `lan`, `folder`, `cloud` or `memory`.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Lan => "lan",
            Self::Folder => "folder",
            Self::Cloud => "cloud",
            Self::Memory => "memory",
        }
    }
}

/// State of a backend after its last call.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Health {
    /// Nothing happened yet, or nobody else is there (alone on the LAN).
    #[default]
    Idle,
    /// The last round reached the other devices.
    Online,
    /// Reached, but this device cannot write: it only receives.
    ReadOnly,
    /// No family keys: nothing moves (BUG-040).
    Unpaired,
    /// A Kinolune+ path without the entitlement: nothing moves.
    NotEntitled,
    /// The last round failed; [`BackendStatus::error`] says why.
    Failed,
}

/// What the app shows about one path ([`SyncBackend::status`]).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct BackendStatus {
    /// The path; `None` only in `Default`.
    pub kind: Option<BackendKind>,
    pub health: Health,
    /// Other devices this path reached in the last round, sorted.
    pub peers: Vec<String>,
    /// End of the last round that reached the path (the caller's clock,
    /// Unix ms).
    pub last_ok_ms: Option<u64>,
    /// Code of the last failure ([`codes`]), cleared by a good round.
    pub error: Option<&'static str>,
    /// Lines or ops of others skipped in the last round (broken, newer,
    /// refused).
    pub skipped: usize,
}

impl BackendStatus {
    fn new(kind: BackendKind) -> Self {
        Self {
            kind: Some(kind),
            ..Self::default()
        }
    }

    fn ok(&mut self, health: Health, now_ms: u64) {
        self.health = health;
        self.error = None;
        self.last_ok_ms = Some(now_ms);
    }

    fn failed(&mut self, e: &BackendError) {
        self.health = match e {
            BackendError::Unpaired => Health::Unpaired,
            BackendError::NotEntitled => Health::NotEntitled,
            _ => Health::Failed,
        };
        self.error = Some(e.code());
    }
}

/// What [`SyncBackend::send`] did.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Sent {
    /// Ops handed on (after what must not go this way was dropped).
    pub ops: usize,
    /// Nothing was delivered: the ops stay queued for the next round (a
    /// read-only folder, no family keys).
    pub held: bool,
    /// The path lost what this device sent before (an unsigned folder
    /// journal rewritten, BUG-040): queue the own ops again.
    pub resend_own: bool,
}

/// What [`SyncBackend::receive`] did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Received {
    /// Other devices seen in this round, sorted.
    pub peers: Vec<String>,
    /// Ops handed to `apply`.
    pub ops: usize,
    /// Ops that changed something here (`apply` returned true).
    pub changed: usize,
    /// Ops or lines skipped (broken, refused, `apply` failed).
    pub skipped: usize,
    /// Own ops the path now holds for good (a LAN hub acked them): drop
    /// them from the outbox.
    pub acked: Vec<OpId>,
}

/// Error of a backend.
#[derive(Debug, thiserror::Error)]
pub enum BackendError {
    /// No family keys (BUG-040).
    #[error("sync needs the family's keys")]
    Unpaired,
    /// A Kinolune+ path without the entitlement (ADR-0136).
    #[error("this sync path needs Kinolune+")]
    NotEntitled,
    /// The path is not reachable now.
    #[error("sync path unavailable")]
    Unavailable,
    /// The shared folder failed.
    #[error(transparent)]
    Folder(FolderError),
    /// An op could not be encoded or a device id is not usable.
    #[error(transparent)]
    Sync(#[from] crate::Error),
}

impl From<FolderError> for BackendError {
    fn from(e: FolderError) -> Self {
        match e {
            FolderError::Unsigned => Self::Unpaired,
            FolderError::Sync(e) => Self::Sync(e),
            e @ (FolderError::Vfs(_) | FolderError::Sealing) => Self::Folder(e),
        }
    }
}

impl BackendError {
    /// Stable code for the UI ([`codes`]).
    #[must_use]
    pub fn code(&self) -> &'static str {
        match self {
            Self::Unpaired => codes::UNPAIRED,
            Self::NotEntitled => codes::NOT_ENTITLED,
            Self::Unavailable => codes::UNAVAILABLE,
            Self::Folder(FolderError::Vfs(v)) => match v.kind() {
                ErrorKind::Unavailable | ErrorKind::TimedOut | ErrorKind::NotFound => {
                    codes::UNAVAILABLE
                }
                ErrorKind::PermissionDenied | ErrorKind::AuthenticationFailed => codes::DENIED,
                ErrorKind::StorageFull => codes::FULL,
                _ => codes::OTHER,
            },
            Self::Folder(FolderError::Unsigned) => codes::UNPAIRED,
            Self::Folder(FolderError::Sync(_) | FolderError::Sealing) | Self::Sync(_) => {
                codes::OTHER
            }
        }
    }
}

/// Applies one received op here: `Ok(true)` if it changed something, an
/// error skips the op.
pub type Apply<'a> = dyn FnMut(&Op) -> Result<bool, String> + 'a;

/// One way of delivering the op journal between the family's devices.
pub trait SyncBackend {
    /// Which path this is.
    fn kind(&self) -> BackendKind;

    /// Hands this device's (`me`) ops to the path. Ops it must not carry
    /// are dropped silently (secrets never go into a folder). `now_ms` is
    /// the caller's clock.
    fn send(&mut self, me: &str, ops: &[Op], now_ms: u64) -> Result<Sent, BackendError>;

    /// Gives every op of the other devices that arrived since `cursors` to
    /// `apply` and moves the cursors past them. Ops are idempotent, so a
    /// backend may hand an op twice; it never hands `me`'s own ops.
    fn receive(
        &mut self,
        me: &str,
        cursors: &mut Cursors,
        now_ms: u64,
        apply: &mut Apply<'_>,
    ) -> Result<Received, BackendError>;

    /// What the app shows about this path.
    fn status(&self) -> BackendStatus;
}

impl<B: SyncBackend + ?Sized> SyncBackend for Box<B> {
    fn kind(&self) -> BackendKind {
        (**self).kind()
    }

    fn send(&mut self, me: &str, ops: &[Op], now_ms: u64) -> Result<Sent, BackendError> {
        (**self).send(me, ops, now_ms)
    }

    fn receive(
        &mut self,
        me: &str,
        cursors: &mut Cursors,
        now_ms: u64,
        apply: &mut Apply<'_>,
    ) -> Result<Received, BackendError> {
        (**self).receive(me, cursors, now_ms, apply)
    }

    fn status(&self) -> BackendStatus {
        (**self).status()
    }
}

/// One round over `backend`: send `outgoing`, then receive. The send error
/// stops the round (the status says why); `Sent` and `Received` of a good
/// round.
pub fn round(
    backend: &mut dyn SyncBackend,
    me: &str,
    outgoing: &[Op],
    cursors: &mut Cursors,
    now_ms: u64,
    apply: &mut Apply<'_>,
) -> Result<(Sent, Received), BackendError> {
    let sent = backend.send(me, outgoing, now_ms)?;
    let received = backend.receive(me, cursors, now_ms, apply)?;
    Ok((sent, received))
}

/// [`SyncBackend`] over the journals of a shared folder (SYNC-007,
/// ADR-0129): `send` appends to this device's journal and compacts it when
/// it grew ([`should_compact`](crate::folder::should_compact)), `receive` reads the others' from
/// the cursors. Built for one round: the caller keeps the cursors and the
/// size of the last snapshot between rounds.
#[derive(Debug)]
pub struct FolderBackend<'a> {
    folder: Folder<'a>,
    snapshot: u64,
    report: Option<ReadReport>,
    status: BackendStatus,
}

impl<'a> FolderBackend<'a> {
    /// The backend over `folder`, whose own journal was `snapshot_size`
    /// bytes after its last compaction (0 if never).
    pub fn new(folder: Folder<'a>, snapshot_size: u64) -> Self {
        Self {
            folder,
            snapshot: snapshot_size,
            report: None,
            status: BackendStatus::new(BackendKind::Folder),
        }
    }

    /// The folder.
    pub fn folder(&self) -> &Folder<'a> {
        &self.folder
    }

    /// Size of the own journal after its last compaction: keep it for the
    /// next round.
    pub fn snapshot_size(&self) -> u64 {
        self.snapshot
    }

    /// The full report of the last `receive` (refusals by kind, holes).
    pub fn last_report(&self) -> Option<&ReadReport> {
        self.report.as_ref()
    }

    /// Compacts the own journal now, whatever its size (normally `send`
    /// decides). The new size, or `None` if nothing was done.
    pub fn compact_now(&mut self, me: &str, now_ms: u64) -> Result<Option<u64>, BackendError> {
        let size = self.folder.compact(me, now_ms)?;
        if let Some(size) = size {
            self.snapshot = size;
        }
        Ok(size)
    }

    /// BUG-725: a journal that became too big for its place is compacted
    /// and the ops written again, once. Not when it has hardly grown since
    /// its last compaction: megabytes would go there for nothing, every
    /// round.
    fn write(&mut self, me: &str, ops: &[Op], now_ms: u64) -> Result<Written, FolderError> {
        let full = match self.folder.write(me, ops, now_ms) {
            Err(FolderError::Vfs(e)) if e.kind() == ErrorKind::StorageFull => e,
            done => return done,
        };
        let size = self.folder.journal_size(me).unwrap_or(0);
        if size <= self.snapshot.saturating_add(self.snapshot / 32) {
            return Err(full.into());
        }
        if !self.shrink(me, size, now_ms) {
            return Err(full.into());
        }
        self.folder.write(me, ops, now_ms)
    }

    /// Compacts the own journal of `size` bytes; `false`: it is as it was.
    /// One without room for the rewrite counts as just compacted (BUG-725):
    /// reading all of it again helps only after it has grown.
    fn shrink(&mut self, me: &str, size: u64, now_ms: u64) -> bool {
        match self.folder.compact(me, now_ms) {
            Ok(Some(size)) => {
                self.snapshot = size;
                true
            }
            Err(FolderError::Vfs(e)) if e.kind() == ErrorKind::StorageFull => {
                self.snapshot = size;
                false
            }
            Ok(None) | Err(_) => false,
        }
    }
}

impl SyncBackend for FolderBackend<'_> {
    fn kind(&self) -> BackendKind {
        BackendKind::Folder
    }

    /// Without the family's keys only an empty journal is written (the
    /// others see this device) and the ops are held.
    fn send(&mut self, me: &str, ops: &[Op], now_ms: u64) -> Result<Sent, BackendError> {
        let trusted = self.folder.signs_as(me);
        let ops = if trusted { ops } else { &[] };
        let written = match self.write(me, ops, now_ms) {
            Ok(w) => w,
            Err(e) => {
                let e = BackendError::from(e);
                self.status.failed(&e);
                return Err(e);
            }
        };
        if written.migrated {
            self.snapshot = written.size;
        }
        if !written.read_only && self.folder.wants_compact(written.size, self.snapshot) {
            // A failed compaction leaves the journal as it was.
            self.shrink(me, written.size, now_ms);
        }
        let health = if !trusted {
            Health::Unpaired
        } else if written.read_only {
            Health::ReadOnly
        } else {
            Health::Online
        };
        self.status.ok(health, now_ms);
        if !trusted {
            self.status.error = Some(codes::UNPAIRED);
        }
        Ok(Sent {
            ops: written.ops,
            held: !trusted || written.read_only,
            resend_own: written.migrated,
        })
    }

    fn receive(
        &mut self,
        me: &str,
        cursors: &mut Cursors,
        now_ms: u64,
        apply: &mut Apply<'_>,
    ) -> Result<Received, BackendError> {
        let report = match self.folder.read(me, cursors, now_ms, apply) {
            Ok(r) => r,
            Err(e) => {
                let e = BackendError::from(e);
                self.status.failed(&e);
                return Err(e);
            }
        };
        // Every journal in the folder; `last_report` tells the refused ones.
        let peers = report.devices.clone();
        let skipped = report.skipped + report.newer;
        if self.status.health == Health::Idle {
            self.status.ok(Health::Online, now_ms);
        }
        self.status.peers.clone_from(&peers);
        self.status.skipped = skipped;
        let received = Received {
            peers,
            ops: report.ops,
            changed: report.changed,
            skipped,
            acked: Vec::new(),
        };
        self.report = Some(report);
        Ok(received)
    }

    fn status(&self) -> BackendStatus {
        self.status.clone()
    }
}

/// Journals of a family in memory, one list of ops per device: the third,
/// reference implementation (tests, and the contract a new backend
/// follows). Clone it to share between devices.
#[derive(Debug, Clone, Default)]
pub struct MemoryHub {
    journals: Arc<Mutex<BTreeMap<String, Vec<Op>>>>,
}

impl MemoryHub {
    /// An empty hub.
    pub fn new() -> Self {
        Self::default()
    }

    /// A device's way to the hub.
    pub fn backend(&self) -> MemoryBackend {
        MemoryBackend {
            hub: self.clone(),
            online: true,
            status: BackendStatus::new(BackendKind::Memory),
        }
    }

    /// Ops `device` has sent so far.
    pub fn len(&self, device: &str) -> usize {
        self.lock().get(device).map_or(0, Vec::len)
    }

    /// Whether no device sent anything yet.
    pub fn is_empty(&self) -> bool {
        self.lock().values().all(Vec::is_empty)
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, BTreeMap<String, Vec<Op>>> {
        self.journals.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// One device's [`SyncBackend`] over a [`MemoryHub`].
#[derive(Debug)]
pub struct MemoryBackend {
    hub: MemoryHub,
    online: bool,
    status: BackendStatus,
}

impl MemoryBackend {
    /// Takes the device off the hub (`false`) or back on: offline, every
    /// call fails with [`BackendError::Unavailable`].
    pub fn set_online(&mut self, online: bool) {
        self.online = online;
    }

    fn check(&mut self) -> Result<(), BackendError> {
        if self.online {
            return Ok(());
        }
        let e = BackendError::Unavailable;
        self.status.failed(&e);
        Err(e)
    }
}

impl SyncBackend for MemoryBackend {
    fn kind(&self) -> BackendKind {
        BackendKind::Memory
    }

    fn send(&mut self, me: &str, ops: &[Op], now_ms: u64) -> Result<Sent, BackendError> {
        self.check()?;
        if !crate::hlc::is_valid_device_id(me) {
            return Err(crate::Error::Invalid("device id").into());
        }
        let ops: Vec<Op> = ops
            .iter()
            .filter(|op| op.hlc.device == me)
            .cloned()
            .collect();
        let count = ops.len();
        self.hub
            .lock()
            .entry(me.to_owned())
            .or_default()
            .extend(ops);
        self.status.ok(Health::Online, now_ms);
        Ok(Sent {
            ops: count,
            ..Sent::default()
        })
    }

    fn receive(
        &mut self,
        me: &str,
        cursors: &mut Cursors,
        now_ms: u64,
        apply: &mut Apply<'_>,
    ) -> Result<Received, BackendError> {
        self.check()?;
        // Copy what is new first: `apply` must not run under the lock.
        let new: Vec<(String, Vec<Op>)> = {
            let journals = self.hub.lock();
            journals
                .iter()
                .filter(|(device, _)| device.as_str() != me)
                .map(|(device, ops)| {
                    let from = cursors
                        .get(device)
                        .map_or(0, |c| usize::try_from(c.offset).unwrap_or(usize::MAX));
                    (device.clone(), ops.get(from..).unwrap_or_default().to_vec())
                })
                .collect()
        };
        let mut received = Received::default();
        for (device, ops) in new {
            let cursor = cursors.entry(device.clone()).or_default();
            for op in &ops {
                received.ops += 1;
                match apply(op) {
                    Ok(true) => received.changed += 1,
                    Ok(false) => {}
                    Err(_) => received.skipped += 1,
                }
                cursor.offset += 1;
                cursor.seq = cursor.offset;
            }
            received.peers.push(device);
        }
        self.status.ok(Health::Online, now_ms);
        self.status.peers.clone_from(&received.peers);
        self.status.skipped = received.skipped;
        Ok(received)
    }

    fn status(&self) -> BackendStatus {
        self.status.clone()
    }
}

/// The Kinolune+ cloud path (SUB-012): a transport inside, asked only while
/// `Entitlements` allows [`Feature::CloudSync`]. Checked on every call, so
/// the end of a subscription stops it at once; the free paths go on. The
/// E2E transport itself is SUB-012; until then tests put a
/// [`MemoryBackend`] inside.
pub struct CloudBackend<B> {
    inner: B,
    entitlements: Arc<dyn Entitlements>,
}

impl<B: std::fmt::Debug> std::fmt::Debug for CloudBackend<B> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CloudBackend")
            .field("inner", &self.inner)
            .finish_non_exhaustive()
    }
}

impl<B: SyncBackend> CloudBackend<B> {
    /// The cloud path over `inner`, allowed by `entitlements`.
    pub fn new(inner: B, entitlements: Arc<dyn Entitlements>) -> Self {
        Self {
            inner,
            entitlements,
        }
    }

    /// Whether the cloud may be used now.
    pub fn allowed(&self) -> bool {
        self.entitlements.allows(Feature::CloudSync)
    }

    /// The transport inside.
    pub fn inner(&self) -> &B {
        &self.inner
    }
}

impl<B: SyncBackend> SyncBackend for CloudBackend<B> {
    fn kind(&self) -> BackendKind {
        BackendKind::Cloud
    }

    fn send(&mut self, me: &str, ops: &[Op], now_ms: u64) -> Result<Sent, BackendError> {
        if !self.allowed() {
            return Err(BackendError::NotEntitled);
        }
        self.inner.send(me, ops, now_ms)
    }

    fn receive(
        &mut self,
        me: &str,
        cursors: &mut Cursors,
        now_ms: u64,
        apply: &mut Apply<'_>,
    ) -> Result<Received, BackendError> {
        if !self.allowed() {
            return Err(BackendError::NotEntitled);
        }
        self.inner.receive(me, cursors, now_ms, apply)
    }

    fn status(&self) -> BackendStatus {
        if !self.allowed() {
            return BackendStatus {
                health: Health::NotEntitled,
                error: Some(codes::NOT_ENTITLED),
                ..BackendStatus::new(BackendKind::Cloud)
            };
        }
        BackendStatus {
            kind: Some(BackendKind::Cloud),
            ..self.inner.status()
        }
    }
}
