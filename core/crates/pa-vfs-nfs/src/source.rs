// SPDX-License-Identifier: MPL-2.0
//! [`NfsFile`]: an opened file, read in order through a window of requests
//! in flight, or anywhere with single reads.

use std::collections::VecDeque;
use std::fmt;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use pa_vfs::{ByteSource, VfsPath};

use crate::conn::{Session, busy, lock};
use crate::error::{Fail, bad_reply};
use crate::fs::{Inner, Node};
use crate::proto::{self, Fh, Ver};
use crate::rpc::Rpc;

/// Positioned streams kept per file: a player reads the video and now and
/// then the index at the end.
const MAX_STREAMS: usize = 2;
/// Largest direct read; bigger buffers get a short one.
const MAX_FETCH: usize = 8 * 1024 * 1024;

/// A piece of the file asked for and maybe here.
struct Chunk {
    offset: u64,
    len: u32,
    xid: u32,
    /// Shorter than `len` only where the file ends early.
    data: Option<Vec<u8>>,
}

/// Reads in order from one place on a connection of its own.
struct Stream {
    rpc: Rpc,
    /// Consecutive pieces; the front one holds the position.
    chunks: VecDeque<Chunk>,
    /// Where the next request starts.
    next: u64,
    /// Requests kept in flight; grows while the reads stay in order.
    window: usize,
}

pub(crate) struct NfsFile {
    inner: Arc<Inner>,
    path: VfsPath,
    fh: Mutex<Fh>,
    size: u64,
    random: AtomicBool,
    streams: Mutex<Vec<Stream>>,
}

impl fmt::Debug for NfsFile {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("NfsFile")
            .field("path", &self.path)
            .field("size", &self.size)
            .finish_non_exhaustive()
    }
}

/// Takes the reply of a read of `len` bytes at `offset`; asks for the rest
/// when the server sent less without the file ending.
fn receive(
    rpc: &mut Rpc,
    ver: Ver,
    fh: &Fh,
    mut xid: u32,
    offset: u64,
    len: u32,
) -> Result<Vec<u8>, Fail> {
    let mut out = Vec::new();
    loop {
        let reply = rpc.recv(xid)?;
        let (data, eof) = proto::read_data(ver, &reply)?;
        let left = len as usize - out.len();
        if data.len() > left {
            return Err(bad_reply());
        }
        out.extend_from_slice(data);
        if eof || data.is_empty() || data.len() == left {
            return Ok(out);
        }
        let at = offset + out.len() as u64;
        xid = proto::send_read(rpc, ver, fh, at, len - out.len() as u32)?;
    }
}

impl Stream {
    /// Whether a read at `offset` continues this stream.
    fn has(&self, offset: u64) -> bool {
        offset <= self.next && self.chunks.front().map_or(self.next, |c| c.offset) <= offset
    }

    /// Reads at `offset`: waits for the first piece only, so the bytes in
    /// hand are not held back for the next one.
    fn read(
        &mut self,
        s: &Session,
        fh: &Fh,
        size: u64,
        offset: u64,
        buf: &mut [u8],
        ahead: usize,
    ) -> Result<usize, Fail> {
        let most = (ahead / s.chunk as usize).max(1);
        let mut done = 0;
        while done < buf.len() {
            let at = offset + done as u64;
            while let Some(c) = self.chunks.front()
                && c.offset + u64::from(c.len) <= at
            {
                if c.data.is_none() {
                    self.rpc.abandon(c.xid);
                }
                self.chunks.pop_front();
                self.window = (self.window * 2).min(most);
            }
            while self.chunks.len() < self.window && self.next < size {
                let len = u32::try_from(size - self.next)
                    .unwrap_or(u32::MAX)
                    .min(s.chunk);
                let xid = proto::send_read(&mut self.rpc, s.ver, fh, self.next, len)?;
                self.chunks.push_back(Chunk {
                    offset: self.next,
                    len,
                    xid,
                    data: None,
                });
                self.next += u64::from(len);
            }
            let Some(c) = self.chunks.front_mut() else {
                break;
            };
            if c.data.is_none() && done > 0 {
                break;
            }
            let data = match c.data.take() {
                Some(d) => d,
                None => receive(&mut self.rpc, s.ver, fh, c.xid, c.offset, c.len)?,
            };
            let data = c.data.insert(data);
            let from = usize::try_from(at - c.offset).unwrap_or(usize::MAX);
            // Nothing there: the file is shorter than it was.
            let Some(rest) = data.get(from..).filter(|r| !r.is_empty()) else {
                break;
            };
            let n = rest.len().min(buf.len() - done);
            buf[done..done + n].copy_from_slice(&rest[..n]);
            done += n;
        }
        Ok(done)
    }
}

impl NfsFile {
    pub(crate) fn new(inner: Arc<Inner>, path: VfsPath, node: Node) -> Self {
        Self {
            inner,
            path,
            size: node.attr.size,
            fh: Mutex::new(node.fh),
            random: AtomicBool::new(false),
            streams: Mutex::new(Vec::new()),
        }
    }

    /// Reads through a stream. It is taken out while it works, so another
    /// thread reads elsewhere in the file at the same time.
    fn stream(&self, s: &Session, offset: u64, buf: &mut [u8]) -> Result<usize, Fail> {
        let fh = lock(&self.fh).clone();
        let ahead = self.inner.pool.cfg.read_ahead;
        let known = {
            let mut streams = lock(&self.streams);
            let i = streams.iter().position(|x| x.has(offset));
            i.map(|i| streams.remove(i))
        };
        if let Some(mut st) = known {
            match st.read(s, &fh, self.size, offset, buf, ahead) {
                // Dropped by the server while the film was paused, or a
                // network change: a new connection.
                Err(Fail::Vfs(e)) if e.kind().is_transient() => {}
                r => return self.keep(st, r),
            }
        }
        let mut st = Stream {
            rpc: self.inner.pool.connect(s)?,
            chunks: VecDeque::new(),
            next: offset,
            window: 1,
        };
        let r = st.read(s, &fh, self.size, offset, buf, ahead);
        self.keep(st, r)
    }

    fn keep(&self, st: Stream, r: Result<usize, Fail>) -> Result<usize, Fail> {
        if r.is_ok() {
            let mut streams = lock(&self.streams);
            // The one used longest ago goes.
            if streams.len() >= MAX_STREAMS {
                streams.remove(0);
            }
            streams.push(st);
        }
        r
    }

    /// Reads exactly this range with requests side by side.
    fn direct(&self, s: &Session, offset: u64, buf: &mut [u8]) -> Result<usize, Fail> {
        let fh = lock(&self.fh).clone();
        self.inner.pool.with(s, |rpc| {
            let mut sent = Vec::new();
            let mut at = offset;
            for part in buf.chunks(s.chunk as usize) {
                let len = part.len() as u32;
                sent.push((at, len, proto::send_read(rpc, s.ver, &fh, at, len)?));
                at += u64::from(len);
            }
            let mut done = 0;
            let mut end = false;
            for (at, len, xid) in sent {
                if end {
                    rpc.abandon(xid);
                    continue;
                }
                let data = receive(rpc, s.ver, &fh, xid, at, len)?;
                buf[done..done + data.len()].copy_from_slice(&data);
                done += data.len();
                end = data.len() < len as usize;
            }
            Ok(done)
        })
    }

    fn once(&self, offset: u64, buf: &mut [u8]) -> Result<usize, Fail> {
        let s = self.inner.pool.session()?;
        if self.random.load(Ordering::Relaxed) || self.inner.pool.cfg.read_ahead == 0 {
            self.direct(&s, offset, buf)
        } else {
            busy(|| self.stream(&s, offset, buf))
        }
    }
}

impl ByteSource for NfsFile {
    fn size(&self) -> u64 {
        self.size
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        if buf.is_empty() || offset >= self.size {
            return Ok(0);
        }
        let left = usize::try_from(self.size - offset).unwrap_or(usize::MAX);
        let want = buf.len().min(left).min(MAX_FETCH);
        let buf = &mut buf[..want];
        let r = match self.once(offset, buf) {
            Err(e) if e.is_stale() => {
                // The export was made anew, or the file was replaced: the
                // handle of the same path now.
                lock(&self.streams).clear();
                let node = self.inner.node(&self.path)?;
                *lock(&self.fh) = node.fh;
                self.once(offset, buf)
            }
            r => r,
        };
        r.map_err(|e| e.into_vfs(&self.path))
    }

    fn hint_random_access(&self) {
        self.random.store(true, Ordering::Relaxed);
        lock(&self.streams).clear();
    }
}
