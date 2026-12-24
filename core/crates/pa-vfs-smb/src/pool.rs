// SPDX-License-Identifier: MPL-2.0
//! Pool of libsmb2 contexts. A context serves one request at a time, so
//! parallel listing, reads and prefetch each take their own connection.

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::thread;
use std::time::Instant;

use pa_smb2::{Context, FileId, Smb2Lib, Version};
use pa_vfs::{ErrorKind, Result, VfsError};

use crate::config::SmbConfig;
use crate::fs::FsInner;

/// Open files kept per connection; older handles are closed.
const FILES_PER_CONNECTION: usize = 16;

/// One connected context and the files it has open.
pub(crate) struct Conn {
    pub(crate) ctx: Context,
    files: HashMap<String, FileId>,
    order: VecDeque<String>,
}

impl Conn {
    /// Handle of `path` on this connection, opening it if needed.
    pub(crate) fn file(&mut self, path: &str) -> std::result::Result<FileId, pa_smb2::Error> {
        if let Some(id) = self.files.get(path) {
            return Ok(*id);
        }
        let id = self.ctx.open(path)?;
        self.files.insert(path.to_owned(), id);
        self.order.push_back(path.to_owned());
        while self.order.len() > FILES_PER_CONNECTION {
            if let Some(old) = self.order.pop_front()
                && let Some(old_id) = self.files.remove(&old)
            {
                // A failed close only leaks a server handle until logoff.
                let _ = self.ctx.close(old_id);
            }
        }
        Ok(id)
    }

    /// Closes the cached read handles of `path` and everything below it:
    /// they are opened without delete sharing, so the server refuses to
    /// rename or delete a file while one is open (NET-023).
    pub(crate) fn forget_under(&mut self, path: &str) {
        let hit: Vec<String> = self
            .files
            .keys()
            .filter(|p| is_under(p, path))
            .cloned()
            .collect();
        for p in hit {
            self.forget(&p);
        }
    }

    /// Forgets (and closes) the handle of `path` after an error on it.
    pub(crate) fn forget(&mut self, path: &str) {
        if let Some(id) = self.files.remove(path) {
            self.order.retain(|p| p != path);
            let _ = self.ctx.close(id);
        }
    }

    /// Cached files nobody has open any more.
    fn stale(&self, open: &HashMap<String, usize>) -> Vec<String> {
        self.files
            .keys()
            .filter(|p| !open.contains_key(*p))
            .cloned()
            .collect()
    }
}

struct State {
    idle: Vec<Conn>,
    total: usize,
    /// Files open now ([`OpenFile`]) and how many times. Only these keep
    /// their server handles between requests.
    open: HashMap<String, usize>,
}

/// Keeps the server handles of one file cached. The last one of a path
/// closes them: the server refuses to delete or rename a file with an open
/// handle, for this app and for everybody else (BUG-204).
pub(crate) struct OpenFile {
    fs: Arc<FsInner>,
    path: String,
}

impl OpenFile {
    pub(crate) fn new(fs: Arc<FsInner>, path: String) -> Self {
        *fs.pool.lock().open.entry(path.clone()).or_insert(0) += 1;
        Self { fs, path }
    }

    pub(crate) fn fs(&self) -> &FsInner {
        &self.fs
    }

    pub(crate) fn path(&self) -> &str {
        &self.path
    }
}

impl Drop for OpenFile {
    fn drop(&mut self) {
        let conns = self.fs.pool.release(&self.path);
        if conns.is_empty() {
            return;
        }
        // Closing asks the server and may wait for it, and the dropping
        // thread may be the player's or the UI's.
        let conns = Arc::new(Mutex::new(conns));
        let work = {
            let (fs, conns) = (Arc::clone(&self.fs), Arc::clone(&conns));
            move || fs.pool.give_back_all(&conns)
        };
        if thread::Builder::new()
            .name("pa-smb-close".into())
            .spawn(work)
            .is_err()
        {
            self.fs.pool.give_back_all(&conns);
        }
    }
}

/// Bounded pool of connections to one share.
pub(crate) struct Pool {
    lib: &'static Smb2Lib,
    config: SmbConfig,
    /// Current upper bound: `config.max_connections`, raised when a
    /// stream needs more parallel blocks (NET-021).
    limit: AtomicUsize,
    state: Mutex<State>,
    freed: Condvar,
}

impl Pool {
    pub(crate) fn new(lib: &'static Smb2Lib, config: SmbConfig) -> Self {
        Self {
            lib,
            limit: AtomicUsize::new(config.max_connections),
            config,
            state: Mutex::new(State {
                idle: Vec::new(),
                total: 0,
                open: HashMap::new(),
            }),
            freed: Condvar::new(),
        }
    }

    pub(crate) fn config(&self) -> &SmbConfig {
        &self.config
    }

    /// Raises the upper bound to `n` (never lowers it). Connections stay
    /// open until the file system is dropped: closing a live libsmb2
    /// context in the middle of a stream crashed in
    /// `smb2_destroy_context` on the lossy netem profile (NET-021), and an
    /// idle connection costs the server little.
    pub(crate) fn set_limit(&self, n: usize) {
        self.limit.fetch_max(n, Ordering::Relaxed);
        self.freed.notify_all();
    }

    fn limit(&self) -> usize {
        self.limit.load(Ordering::Relaxed)
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Runs `op` on a pooled connection. A transient failure (the
    /// connection dropped or timed out) discards that connection and runs
    /// `op` once more on a new one, never on another idle one: after a
    /// sleep or a restart of the server all of them are dead (BUG-266).
    /// `op` must be idempotent.
    pub(crate) fn with_conn<T>(
        &self,
        what: &str,
        mut op: impl FnMut(&mut Conn) -> std::result::Result<T, pa_smb2::Error>,
    ) -> Result<T> {
        let mut conn = self.take()?;
        let r = op(&mut conn).map_err(|e| map_error(what, &e));
        if !is_lost(&r) {
            self.give_back(conn);
            return r;
        }
        let mut conn = self.replace(conn)?;
        let r = op(&mut conn).map_err(|e| map_error(what, &e));
        if is_lost(&r) {
            self.discard(conn);
        } else {
            self.give_back(conn);
        }
        r
    }

    /// Like [`with_conn`](Self::with_conn) but runs `op` once, for writes
    /// that consume their data: a transient failure discards the
    /// connection and is returned.
    pub(crate) fn with_conn_once<T>(&self, op: impl FnOnce(&mut Conn) -> Result<T>) -> Result<T> {
        let mut conn = self.take()?;
        let r = op(&mut conn);
        if is_lost(&r) {
            self.discard(conn);
        } else {
            self.give_back(conn);
        }
        r
    }

    /// Closes cached read handles under `path` on every idle connection
    /// (see [`Conn::forget_under`]).
    pub(crate) fn forget_under(&self, path: &str) {
        let mut st = self.lock();
        for c in &mut st.idle {
            c.forget_under(path);
        }
    }

    fn take(&self) -> Result<Conn> {
        let deadline = Instant::now() + self.config.timeout;
        let mut st = self.lock();
        loop {
            if let Some(conn) = st.idle.pop() {
                return Ok(conn);
            }
            if st.total < self.limit() {
                st.total += 1;
                drop(st);
                return self.connect_counted();
            }
            let now = Instant::now();
            if now >= deadline {
                return Err(VfsError::new(
                    ErrorKind::TimedOut,
                    format!(
                        "smb://{}/{}: all {} connections busy",
                        self.config.server,
                        self.config.share,
                        self.limit()
                    ),
                ));
            }
            st = self
                .freed
                .wait_timeout(st, deadline - now)
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
    }

    /// Returns a connection to the pool, first closing the files that were
    /// closed while it was busy.
    fn give_back(&self, mut conn: Conn) {
        loop {
            let mut st = self.lock();
            let stale = conn.stale(&st.open);
            if stale.is_empty() {
                st.idle.push(conn);
                break;
            }
            drop(st);
            for path in stale {
                conn.forget(&path);
            }
        }
        self.freed.notify_one();
    }

    fn give_back_all(&self, conns: &Mutex<Vec<Conn>>) {
        let conns = std::mem::take(&mut *conns.lock().unwrap_or_else(PoisonError::into_inner));
        for conn in conns {
            self.give_back(conn);
        }
    }

    /// One [`OpenFile`] of `path` less. After the last one, takes the idle
    /// connections that hold a handle of it out of the pool: give them back
    /// to close it. Busy ones close it when they are given back.
    fn release(&self, path: &str) -> Vec<Conn> {
        let mut st = self.lock();
        if let Some(n) = st.open.get_mut(path) {
            *n -= 1;
            if *n > 0 {
                return Vec::new();
            }
            st.open.remove(path);
        }
        let (hit, rest) = std::mem::take(&mut st.idle)
            .into_iter()
            .partition(|c| c.files.contains_key(path));
        st.idle = rest;
        hit
    }

    fn discard(&self, conn: Conn) {
        drop(conn);
        self.uncount();
    }

    /// A new connection in the place of a lost one.
    fn replace(&self, lost: Conn) -> Result<Conn> {
        drop(lost);
        self.connect_counted()
    }

    /// Connects for a place `total` already counts; a failure frees it.
    fn connect_counted(&self) -> Result<Conn> {
        self.connect().inspect_err(|_| self.uncount())
    }

    fn uncount(&self) {
        self.lock().total -= 1;
        self.freed.notify_one();
    }

    /// Opens a new connection with the configured options. Without
    /// credentials it logs on anonymously; if the server refuses that, it
    /// tries again over SMB 2 (a guest session cannot sign, and SMB 3.1.1
    /// requires signing) and as `guest` with an empty password (Samba with
    /// `map to guest = bad user`, Windows with the guest account): all mean
    /// "no password" to a person (UI-028).
    pub(crate) fn connect(&self) -> Result<Conn> {
        let c = &self.config;
        if let Some(cr) = &c.credentials {
            return self.connect_as(&cr.user, &cr.password, cr.domain.as_deref(), c.version);
        }
        let first = match self.connect_as("", "", None, c.version) {
            Ok(conn) => return Ok(conn),
            Err(e) => e,
        };
        if !matches!(
            first.kind(),
            ErrorKind::PermissionDenied | ErrorKind::AuthenticationFailed
        ) || !matches!(c.version, Version::Any | Version::Any2)
        {
            return Err(first);
        }
        self.connect_as("", "", None, Version::Any2)
            .or_else(|_| self.connect_as("guest", "", None, Version::Any2))
            .map_err(|_| first)
    }

    fn connect_as(
        &self,
        user: &str,
        password: &str,
        domain: Option<&str>,
        version: Version,
    ) -> Result<Conn> {
        let c = &self.config;
        let url = format!("smb://{}/{}", c.server, c.share);
        let fail = |e: pa_smb2::Error| map_error(&url, &e);
        let mut ctx = Context::new(self.lib).map_err(fail)?;
        ctx.set_timeout(c.timeout_secs());
        ctx.set_version(version);
        ctx.set_signing(c.signing);
        ctx.set_encryption(c.encryption);
        // An empty user is an anonymous logon, not libsmb2's default of the
        // OS login name.
        ctx.set_credentials(user, password, domain).map_err(fail)?;
        ctx.connect(&c.server, &c.share, Some(user)).map_err(fail)?;
        Ok(Conn {
            ctx,
            files: HashMap::new(),
            order: VecDeque::new(),
        })
    }
}

/// Whether the connection an operation ran on is no good any more.
fn is_lost<T>(r: &Result<T>) -> bool {
    r.as_ref().is_err_and(|e| e.kind().is_transient())
}

/// Marker in the message of a [`ErrorKind::NotFound`] error that means the
/// share itself does not exist on the server (UI-028).
pub const SHARE_NOT_FOUND: &str = "share not found";

/// Maps a libsmb2 error to the backend-neutral kind; `what` is the path or
/// URL (never credentials).
pub(crate) fn map_error(what: &str, e: &pa_smb2::Error) -> VfsError {
    use pa_smb2::ErrorKind as S;
    let kind = match e.kind() {
        S::NotFound => ErrorKind::NotFound,
        S::PermissionDenied => ErrorKind::PermissionDenied,
        S::AuthenticationFailed => ErrorKind::AuthenticationFailed,
        S::NotADirectory => ErrorKind::NotADirectory,
        S::IsADirectory => ErrorKind::IsADirectory,
        S::InvalidPath => ErrorKind::InvalidPath,
        S::Unavailable => ErrorKind::Unavailable,
        S::TimedOut => ErrorKind::TimedOut,
        S::Unsupported | S::LibraryUnavailable => ErrorKind::Unsupported,
        S::AlreadyExists => ErrorKind::AlreadyExists,
        S::StorageFull => ErrorKind::StorageFull,
        S::InUse => ErrorKind::InUse,
        _ => ErrorKind::Other,
    };
    // A tree connect to a share the server does not have
    // (STATUS_BAD_NETWORK_NAME) is "not found" too, but the fix is another
    // share name, not another folder: say so (UI-028), so the app does not
    // talk about a moved folder or a disconnected drive.
    if kind == ErrorKind::NotFound && e.op() == pa_smb2::Op::Connect {
        return VfsError::new(kind, format!("{what}: {SHARE_NOT_FOUND}: {e}"))
            .with_source(e.clone());
    }
    VfsError::new(kind, format!("{what}: {e}")).with_source(e.clone())
}

/// `true` if the share path `p` is `dir` or below it.
fn is_under(p: &str, dir: &str) -> bool {
    dir.is_empty()
        || p == dir
        || (p.len() > dir.len() && p.starts_with(dir) && p.as_bytes()[dir.len()] == b'/')
}
