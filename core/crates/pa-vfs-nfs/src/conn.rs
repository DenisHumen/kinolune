// SPDX-License-Identifier: MPL-2.0
//! Connections: reserved ports, the pool, and finding the version, the root
//! handle and the read size of a source.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, TcpStream, ToSocketAddrs};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use pa_vfs::{ErrorKind, VfsError};
use socket2::{Domain, Protocol, SockAddr, Socket, Type};

use crate::config::{NfsConfig, Version};
use crate::error::{DELAY, Fail, GRACE};
use crate::proto::{self, Fh, Ver};
use crate::rpc::{Rpc, User};

/// Reserved ports tried for the client side, as Linux does (the ones below
/// belong to other services).
const RESERVED: std::ops::RangeInclusive<u16> = 665..=1023;
/// How many reserved ports are tried before an ordinary one.
const RESERVED_TRIES: u32 = 8;
/// Largest single read: small enough that a seek over a slow link gets its
/// first bytes soon, and several are in flight anyway.
const MAX_CHUNK: u32 = 256 * 1024;
/// How often a busy server (`DELAY`, `GRACE`) is asked again.
const BUSY_TRIES: u32 = 5;

pub(crate) fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// What is known about the server after the first contact.
pub(crate) struct Session {
    pub(crate) ver: Ver,
    /// Port of the NFS service.
    port: u16,
    /// The handle of the folder [`mount`](Self::mount).
    pub(crate) root: Fh,
    /// Path on the server that `root` is: empty over v4, the export (or a
    /// folder in it) over v3.
    pub(crate) mount: Vec<String>,
    /// Bytes per read request.
    pub(crate) chunk: u32,
}

pub(crate) struct Pool {
    pub(crate) cfg: NfsConfig,
    idle: Mutex<Vec<Rpc>>,
    session: Mutex<Option<Arc<Session>>>,
    /// Start of the call numbers and of the reserved ports: differs between
    /// connections, so the server does not take a call for a repeated one.
    seed: AtomicU32,
}

/// The components of a server path.
pub(crate) fn components(path: &str) -> Vec<String> {
    path.split('/')
        .filter(|c| !c.is_empty() && *c != ".")
        .map(str::to_owned)
        .collect()
}

fn joined(parts: &[String]) -> String {
    format!("/{}", parts.join("/"))
}

fn chunk_of(max_read: Option<u64>) -> u32 {
    match max_read {
        Some(n) if n >= 512 => u32::try_from(n).unwrap_or(u32::MAX).min(MAX_CHUNK),
        _ => 64 * 1024,
    }
}

/// Connects from a reserved port where the system allows it. Servers
/// export with `secure` by default and refuse other ports.
fn connect_tcp(addr: SocketAddr, timeout: Duration, seed: u32) -> std::io::Result<TcpStream> {
    let ports = u32::from(RESERVED.end() - RESERVED.start()) + 1;
    let any: IpAddr = if addr.is_ipv4() {
        Ipv4Addr::UNSPECIFIED.into()
    } else {
        Ipv6Addr::UNSPECIFIED.into()
    };
    for i in 0..RESERVED_TRIES {
        let offset = (seed.wrapping_add(i * 97) % ports) as u16;
        let from = SocketAddr::new(any, RESERVED.start() + offset);
        let socket = Socket::new(Domain::for_address(addr), Type::STREAM, Some(Protocol::TCP))?;
        match socket.bind(&SockAddr::from(from)) {
            Ok(()) => {}
            // Unix: only root may, every port gives the same answer. On
            // Windows a single port can be reserved for the system.
            Err(e) if cfg!(unix) && e.kind() == std::io::ErrorKind::PermissionDenied => break,
            Err(_) => continue,
        }
        match socket.connect_timeout(&SockAddr::from(addr), timeout) {
            Ok(()) => return Ok(socket.into()),
            // The same pair of ports was used a moment ago.
            Err(e)
                if matches!(
                    e.kind(),
                    std::io::ErrorKind::AddrInUse | std::io::ErrorKind::AddrNotAvailable
                ) => {}
            Err(e) => return Err(e),
        }
    }
    TcpStream::connect_timeout(&addr, timeout)
}

impl Pool {
    pub(crate) fn new(cfg: NfsConfig) -> Self {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.subsec_nanos() ^ d.as_secs() as u32);
        Self {
            cfg,
            idle: Mutex::new(Vec::new()),
            session: Mutex::new(None),
            seed: AtomicU32::new(now),
        }
    }

    /// `host:port` for messages.
    fn place(&self, port: u16) -> String {
        if self.cfg.host.contains(':') {
            format!("[{}]:{port}", self.cfg.host)
        } else {
            format!("{}:{port}", self.cfg.host)
        }
    }

    fn dial(&self, port: u16) -> Result<Rpc, Fail> {
        let place = self.place(port);
        let io = |e| Fail::Vfs(VfsError::from_io(e, &place));
        let seed = self.seed.fetch_add(0x0101_0101, Ordering::Relaxed);
        let mut last = None;
        for addr in (self.cfg.host.as_str(), port)
            .to_socket_addrs()
            .map_err(io)?
        {
            match connect_tcp(addr, self.cfg.timeout, seed) {
                Ok(stream) => {
                    let _ = stream.set_read_timeout(Some(self.cfg.timeout));
                    let _ = stream.set_write_timeout(Some(self.cfg.timeout));
                    let _ = stream.set_nodelay(true);
                    let user = User {
                        uid: self.cfg.uid,
                        gid: self.cfg.gid,
                    };
                    return Ok(Rpc::new(stream, place, user, seed));
                }
                Err(e) => last = Some(e),
            }
        }
        Err(match last {
            Some(e) => io(e),
            None => Fail::Vfs(VfsError::new(
                ErrorKind::Unavailable,
                format!("{place}: no address"),
            )),
        })
    }

    /// Finds the version, the root handle and the read size.
    fn discover(&self) -> Result<Session, Fail> {
        let root = components(&self.cfg.root);
        if self.cfg.version == Version::V3 {
            return self.discover3(&root);
        }
        match self.discover4(&root) {
            Err(e4) if self.cfg.version == Version::Auto && worth_v3(&e4) => {
                self.discover3(&root).map_err(|e3| {
                    // The server has v4 and said why it refuses; v3 is
                    // only not there.
                    let no_v3 = match &e3 {
                        Fail::NoVersion => true,
                        Fail::Vfs(e) => e.kind().is_transient(),
                        Fail::Status(_) => false,
                    };
                    if no_v3 && matches!(e4, Fail::Status(_)) {
                        e4
                    } else {
                        e3
                    }
                })
            }
            r => r,
        }
    }

    fn discover4(&self, root: &[String]) -> Result<Session, Fail> {
        let mut rpc = self.dial(self.cfg.port)?;
        let (fh, max_read) = busy(|| proto::root4(&mut rpc))?;
        // The source folder is checked here so that `Auto` can fall back to
        // v3 when the server shows other paths over v4. A link in the path
        // is followed later.
        let mut at = Arc::clone(&fh);
        for name in root {
            let (next, attr) = busy(|| proto::lookup(&mut rpc, Ver::V4, &at, name))?;
            if attr.kind == proto::Kind::Link {
                break;
            }
            at = next;
        }
        self.put(rpc);
        Ok(Session {
            ver: Ver::V4,
            port: self.cfg.port,
            root: fh,
            mount: Vec::new(),
            chunk: chunk_of(max_read),
        })
    }

    fn discover3(&self, root: &[String]) -> Result<Session, Fail> {
        let ask = |f: fn(&mut Rpc) -> Result<u16, Fail>| {
            self.dial(self.cfg.portmap_port).and_then(|mut r| f(&mut r))
        };
        let mount_port = match self.cfg.mount_port {
            Some(p) => p,
            // Userspace servers answer MOUNT on the NFS port.
            None => ask(proto::mount_port).unwrap_or(self.cfg.port),
        };
        let mut rpc = self.dial(mount_port)?;
        // The export may be a parent of the source folder.
        let mut first = None;
        let mut found = None;
        for n in (0..=root.len()).rev() {
            match proto::mount(&mut rpc, &joined(&root[..n])) {
                Ok(fh) => {
                    found = Some((fh, n));
                    break;
                }
                Err(e @ Fail::Status(_)) => {
                    first.get_or_insert(e);
                }
                Err(e) => return Err(e),
            }
        }
        let Some((fh, n)) = found else {
            let e = first.unwrap_or(Fail::NoVersion);
            return Err(not_exported(&mut rpc, root, e));
        };
        let (mut rpc, port) = match self.dial(self.cfg.port) {
            Ok(r) => (r, self.cfg.port),
            Err(e) => match ask(proto::nfs_port) {
                Ok(p) if p != self.cfg.port => (self.dial(p)?, p),
                _ => return Err(e),
            },
        };
        let max_read = busy(|| proto::max_read3(&mut rpc, &fh))?;
        self.put(rpc);
        Ok(Session {
            ver: Ver::V3,
            port,
            root: fh,
            mount: root[..n].to_vec(),
            chunk: chunk_of(Some(max_read)),
        })
    }

    /// The session, established on the first use.
    pub(crate) fn session(&self) -> Result<Arc<Session>, Fail> {
        let mut slot = lock(&self.session);
        if let Some(s) = slot.as_ref() {
            return Ok(Arc::clone(s));
        }
        let s = Arc::new(self.discover()?);
        *slot = Some(Arc::clone(&s));
        Ok(s)
    }

    /// Forgets the root handle: the server does not know it any more.
    pub(crate) fn reset(&self) {
        *lock(&self.session) = None;
        lock(&self.idle).clear();
    }

    /// A new connection to the NFS service.
    pub(crate) fn connect(&self, s: &Session) -> Result<Rpc, Fail> {
        self.dial(s.port)
    }

    /// Hands a connection back for reuse.
    fn put(&self, rpc: Rpc) {
        let mut idle = lock(&self.idle);
        if idle.len() < self.cfg.max_idle.max(1) {
            idle.push(rpc);
        }
    }

    /// Runs `op` on an idle or new connection. Requests only read, so one
    /// that fails on a pooled connection (dropped by the server while idle)
    /// is repeated on a new one; a busy server is asked again.
    pub(crate) fn with<T>(
        &self,
        s: &Session,
        mut op: impl FnMut(&mut Rpc) -> Result<T, Fail>,
    ) -> Result<T, Fail> {
        // A statement of its own: the guard must not live through `connect`.
        let pooled = lock(&self.idle).pop();
        if let Some(mut rpc) = pooled {
            match busy(|| op(&mut rpc)) {
                Err(Fail::Vfs(e)) if e.kind().is_transient() => {
                    // The others were dropped with it.
                    lock(&self.idle).clear();
                }
                r => return self.finish(rpc, r),
            }
        }
        let mut rpc = self.connect(s)?;
        let r = busy(|| op(&mut rpc));
        self.finish(rpc, r)
    }

    fn finish<T>(&self, rpc: Rpc, r: Result<T, Fail>) -> Result<T, Fail> {
        if matches!(r, Ok(_) | Err(Fail::Status(_))) {
            self.put(rpc);
        }
        r
    }
}

/// The error of a folder that no export covers, with the exports the server
/// names.
fn not_exported(rpc: &mut Rpc, root: &[String], e: Fail) -> Fail {
    let list = proto::exports(rpc).unwrap_or_default();
    let e = e.into_vfs(joined(root));
    if list.is_empty() {
        return Fail::Vfs(e);
    }
    let kind = if root.is_empty() {
        ErrorKind::NotFound
    } else {
        e.kind()
    };
    Fail::Vfs(VfsError::new(
        kind,
        format!("{}; the server exports {}", e.message(), list.join(", ")),
    ))
}

/// Whether NFSv3 may work where v4 failed so: not when nothing answers at
/// all.
fn worth_v3(e: &Fail) -> bool {
    match e {
        Fail::Status(_) | Fail::NoVersion => true,
        Fail::Vfs(e) => e.kind() != ErrorKind::TimedOut,
    }
}

/// Repeats `op` while the server says it is busy.
pub(crate) fn busy<T>(mut op: impl FnMut() -> Result<T, Fail>) -> Result<T, Fail> {
    let mut wait = Duration::from_millis(100);
    for _ in 1..BUSY_TRIES {
        match op() {
            Err(Fail::Status(DELAY | GRACE)) => std::thread::sleep(wait),
            r => return r,
        }
        wait *= 2;
    }
    op()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_split_and_join() {
        assert_eq!(components("//volume1/./video/"), ["volume1", "video"]);
        assert!(components("/").is_empty());
        assert_eq!(joined(&components("a/b")), "/a/b");
        assert_eq!(joined(&[]), "/");
    }

    #[test]
    fn read_sizes_are_capped() {
        assert_eq!(chunk_of(Some(1 << 26)), MAX_CHUNK);
        assert_eq!(chunk_of(Some(32 * 1024)), 32 * 1024);
        assert_eq!(chunk_of(Some(0)), 64 * 1024);
        assert_eq!(chunk_of(None), 64 * 1024);
    }
}
