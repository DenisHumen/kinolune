// SPDX-License-Identifier: MPL-2.0
//! [`NfsFs`]: the [`Vfs`] of one NFS source.

use std::collections::{HashMap, VecDeque};
use std::fmt;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use pa_vfs::{ByteSource, DirEntry, EntryKind, ErrorKind, Metadata, Vfs, VfsError, VfsPath};

use crate::config::NfsConfig;
use crate::conn::{Pool, Session, components, lock};
use crate::error::{Fail, LOOP, NOENT, NOTDIR};
use crate::proto::{self, Attr, Fh, Kind};
use crate::rpc::Rpc;
use crate::source::NfsFile;

/// Links followed in one path, as on Linux.
const MAX_LINKS: u32 = 40;
/// How long the handle of a folder is used without asking for its name
/// again. A folder renamed on the server is seen after this at the latest.
const DIR_TTL: Duration = Duration::from_secs(30);
/// Folders remembered.
const DIR_CACHE: usize = 4096;

/// A folder on the server: its handle and its path without links.
#[derive(Clone)]
struct Dir {
    fh: Fh,
    real: Vec<String>,
}

/// Where a path leads.
pub(crate) struct Node {
    pub(crate) fh: Fh,
    pub(crate) attr: Attr,
    real: Vec<String>,
}

pub(crate) struct Inner {
    pub(crate) pool: Pool,
    /// The source root on the server.
    root: Vec<String>,
    dirs: Mutex<HashMap<Vec<String>, (Instant, Dir)>>,
}

/// An NFS source (NET-005): read-only, over NFSv3 or NFSv4.0.
///
/// Listings and metadata share a small pool of connections; every opened
/// file that is read in order has a connection of its own.
pub struct NfsFs {
    inner: Arc<Inner>,
}

impl fmt::Debug for NfsFs {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let c = &self.inner.pool.cfg;
        f.debug_struct("NfsFs")
            .field("host", &c.host)
            .field("port", &c.port)
            .field("version", &c.version)
            .field("root", &c.root)
            .finish_non_exhaustive()
    }
}

fn metadata_of(a: &Attr) -> Metadata {
    let kind = match a.kind {
        Kind::File => EntryKind::File,
        Kind::Dir => EntryKind::Dir,
        Kind::Link | Kind::Other => EntryKind::Other,
    };
    Metadata {
        kind,
        size: if kind == EntryKind::File { a.size } else { 0 },
        modified_ms: a.modified_ms,
    }
}

impl Inner {
    fn cached(&self, path: &[String]) -> Option<Dir> {
        let dirs = lock(&self.dirs);
        let (at, dir) = dirs.get(path)?;
        (at.elapsed() < DIR_TTL).then(|| dir.clone())
    }

    fn remember(&self, path: &[String], dir: Dir) {
        let mut dirs = lock(&self.dirs);
        if dirs.len() >= DIR_CACHE {
            dirs.retain(|_, (at, _)| at.elapsed() < DIR_TTL);
            if dirs.len() >= DIR_CACHE {
                dirs.clear();
            }
        }
        dirs.insert(path.to_vec(), (Instant::now(), dir));
    }

    /// Runs `op`, once more after forgetting every handle when the server
    /// does not know one (the export was made anew, a folder was deleted).
    fn run<T>(
        &self,
        path: &VfsPath,
        op: impl Fn(&Session, &mut Rpc) -> Result<T, Fail>,
    ) -> pa_vfs::Result<T> {
        let once = || {
            let s = self.pool.session()?;
            self.pool.with(&s, |rpc| op(&s, rpc))
        };
        let mut r = once();
        if r.as_ref().is_err_and(Fail::is_stale) {
            lock(&self.dirs).clear();
            self.pool.reset();
            r = once();
        }
        r.map_err(|e| e.into_vfs(path))
    }

    /// The folder at `real`, a path without links.
    fn real_dir(&self, s: &Session, rpc: &mut Rpc, real: &[String]) -> Result<Dir, Fail> {
        if real.len() <= s.mount.len() {
            return Ok(Dir {
                fh: Arc::clone(&s.root),
                real: s.mount.clone(),
            });
        }
        if let Some(d) = self.cached(real) {
            return Ok(d);
        }
        let mut fh = Arc::clone(&s.root);
        for name in &real[s.mount.len()..] {
            fh = proto::lookup(rpc, s.ver, &fh, name)?.0;
        }
        let dir = Dir {
            fh,
            real: real.to_vec(),
        };
        self.remember(real, dir.clone());
        Ok(dir)
    }

    /// Follows `path` (components on the server) to its end, links
    /// included. A link at the very end that leads nowhere is
    /// [`Kind::Other`], as the [`Metadata`] contract wants.
    fn walk(&self, s: &Session, rpc: &mut Rpc, path: &[String]) -> Result<Node, Fail> {
        let mut last_link = None;
        match self.follow(s, rpc, path, &mut last_link) {
            Err(e) if e.is_missing() => match last_link {
                Some((fh, attr)) => Ok(Node {
                    fh,
                    attr: Attr {
                        kind: Kind::Other,
                        ..attr
                    },
                    real: path.to_vec(),
                }),
                None => Err(e),
            },
            r => r,
        }
    }

    fn follow(
        &self,
        s: &Session,
        rpc: &mut Rpc,
        path: &[String],
        last_link: &mut Option<(Fh, Attr)>,
    ) -> Result<Node, Fail> {
        if !path.starts_with(&s.mount) {
            return Err(Fail::Status(NOENT));
        }
        let base = s.mount.len();
        // Start at the deepest folder known.
        let known = (base + 1..path.len())
            .rev()
            .find_map(|n| self.cached(&path[..n]).map(|d| (n, d)));
        let (mut done, mut dir) = match known {
            Some(k) => k,
            None => (base, self.real_dir(s, rpc, &s.mount)?),
        };
        // What `dir` is by now; `None` means a folder.
        let mut attr: Option<Attr> = None;
        let mut links = 0;
        // Components still to go: those of `path`, and before them those of
        // a link on the way. `own` counts the ones of `path`.
        let mut todo: VecDeque<String> = path[done..].iter().cloned().collect();
        let mut own = todo.len();
        while let Some(name) = todo.pop_front() {
            if todo.len() < own {
                own -= 1;
                done += 1;
            }
            if attr.is_some_and(|a| a.kind != Kind::Dir) {
                return Err(Fail::Status(NOTDIR));
            }
            if name == ".." {
                if dir.real.len() > base {
                    let up = dir.real[..dir.real.len() - 1].to_vec();
                    dir = self.real_dir(s, rpc, &up)?;
                } else if base > 0 {
                    // Above the export nothing can be read over v3.
                    return Err(Fail::Status(NOENT));
                }
                attr = None;
            } else {
                let (fh, a) = proto::lookup(rpc, s.ver, &dir.fh, &name)?;
                if a.kind == Kind::Link {
                    if todo.is_empty() && last_link.is_none() {
                        *last_link = Some((Arc::clone(&fh), a));
                    }
                    links += 1;
                    if links > MAX_LINKS {
                        return Err(Fail::Status(LOOP));
                    }
                    let target = String::from_utf8(proto::readlink(rpc, s.ver, &fh)?)
                        .map_err(|_| Fail::Status(NOENT))?;
                    let mut parts = components(&target);
                    if target.starts_with('/') {
                        // A path on the server; over v3 only inside the
                        // export.
                        if !parts.starts_with(&s.mount) {
                            return Err(Fail::Status(NOENT));
                        }
                        parts.drain(..base);
                        dir = self.real_dir(s, rpc, &s.mount)?;
                    }
                    attr = None;
                    for p in parts.into_iter().rev() {
                        todo.push_front(p);
                    }
                    continue;
                }
                dir.fh = fh;
                dir.real.push(name);
                attr = Some(a);
            }
            // The first `done` components of `path` lead to a folder.
            if todo.len() == own && attr.is_none_or(|a| a.kind == Kind::Dir) {
                self.remember(&path[..done], dir.clone());
            }
        }
        let attr = match attr {
            Some(a) => a,
            None => proto::getattr(rpc, s.ver, &dir.fh)?,
        };
        Ok(Node {
            fh: dir.fh,
            attr,
            real: dir.real,
        })
    }

    /// The path of `path` on the server.
    fn remote(&self, path: &VfsPath) -> Vec<String> {
        let mut full = self.root.clone();
        full.extend(path.components().map(str::to_owned));
        full
    }

    fn list(&self, s: &Session, rpc: &mut Rpc, dir: &VfsPath) -> Result<Vec<DirEntry>, Fail> {
        let full = self.remote(dir);
        let node = self.walk(s, rpc, &full)?;
        if node.attr.kind != Kind::Dir {
            return Err(Fail::Status(NOTDIR));
        }
        let mut out = Vec::new();
        for e in proto::readdir(rpc, s.ver, &node.fh)? {
            let Ok(name) = String::from_utf8(e.name) else {
                continue;
            };
            if matches!(name.as_str(), "" | "." | "..") {
                continue;
            }
            let Ok(path) = dir.join(&name) else { continue };
            let mut full = full.clone();
            full.push(name.clone());
            let attr = match e.attr {
                Some(a) if a.kind != Kind::Link => {
                    if let (Kind::Dir, Some(fh)) = (a.kind, e.fh) {
                        let mut real = node.real.clone();
                        real.push(name.clone());
                        self.remember(&full, Dir { fh, real });
                    }
                    Some(a)
                }
                // A link, or a server that sent the name only.
                _ => match self.walk(s, rpc, &full) {
                    Ok(n) => Some(n.attr),
                    // Deleted since.
                    Err(Fail::Status(NOENT)) => continue,
                    Err(e) if e.is_stale() => continue,
                    // No access to it: shown, not read.
                    Err(Fail::Status(_)) => None,
                    Err(e) => return Err(e),
                },
            };
            let metadata = attr.map_or(
                Metadata {
                    kind: EntryKind::Other,
                    size: 0,
                    modified_ms: None,
                },
                |a| metadata_of(&a),
            );
            out.push(DirEntry {
                name,
                path,
                metadata,
            });
        }
        Ok(out)
    }

    pub(crate) fn node(&self, path: &VfsPath) -> pa_vfs::Result<Node> {
        let full = self.remote(path);
        self.run(path, |s, rpc| self.walk(s, rpc, &full))
    }
}

impl NfsFs {
    /// A source; does not connect yet.
    pub fn new(cfg: NfsConfig) -> pa_vfs::Result<Self> {
        let invalid = |m: &str| Err(VfsError::new(ErrorKind::InvalidPath, m));
        if cfg.host.trim().is_empty() {
            return invalid("NFS source has no host");
        }
        let root = components(&cfg.root);
        if root.iter().any(|c| c == "..") {
            return invalid("the NFS folder must not contain `..`");
        }
        Ok(Self {
            inner: Arc::new(Inner {
                pool: Pool::new(cfg),
                root,
                dirs: Mutex::new(HashMap::new()),
            }),
        })
    }
}

impl Vfs for NfsFs {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        self.inner.run(dir, |s, rpc| self.inner.list(s, rpc, dir))
    }

    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        Ok(metadata_of(&self.inner.node(path)?.attr))
    }

    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        let node = self.inner.node(path)?;
        let (kind, m) = match node.attr.kind {
            Kind::File => {
                let file = NfsFile::new(Arc::clone(&self.inner), path.clone(), node);
                return Ok(Box::new(file));
            }
            Kind::Dir => (ErrorKind::IsADirectory, "is a directory"),
            _ => (ErrorKind::Other, "not a regular file"),
        };
        Err(VfsError::new(kind, format!("{path}: {m}")))
    }
}
