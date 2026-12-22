// SPDX-License-Identifier: MPL-2.0
//! ONC RPC version 2 over TCP (RFC 5531): one connection, any number of
//! calls in flight, `AUTH_SYS` credentials.

use std::collections::{HashMap, HashSet};
use std::io::{Read, Write};
use std::net::TcpStream;

use pa_vfs::{ErrorKind, VfsError};

use crate::error::{Fail, bad_reply};
use crate::xdr::{Reader, Writer};

/// Largest reply accepted: a read of 1 MiB and room for a listing.
const MAX_REPLY: usize = 8 * 1024 * 1024;
const LAST_FRAGMENT: u32 = 1 << 31;
const AUTH_SYS: u32 = 1;

/// The numbers and the name sent with every call. The name is not the
/// device's: servers only log it.
#[derive(Clone, Copy)]
pub(crate) struct User {
    pub(crate) uid: u32,
    pub(crate) gid: u32,
}

/// A program and its version.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct Program(pub(crate) u32, pub(crate) u32);

pub(crate) struct Rpc {
    stream: TcpStream,
    place: String,
    user: User,
    next: u32,
    /// Calls sent whose reply was not taken yet.
    waiting: HashSet<u32>,
    /// Replies that came before somebody asked for them.
    ready: HashMap<u32, Vec<u8>>,
}

impl Rpc {
    /// `stream` has its timeouts set; `place` is `host:port` for messages.
    pub(crate) fn new(stream: TcpStream, place: String, user: User, first: u32) -> Self {
        Self {
            stream,
            place,
            user,
            next: first,
            waiting: HashSet::new(),
            ready: HashMap::new(),
        }
    }

    fn io(&self, e: std::io::Error) -> Fail {
        // A read timeout is `WouldBlock` on Unix; a server that hangs up
        // ends the stream.
        let e = match e.kind() {
            std::io::ErrorKind::WouldBlock => std::io::ErrorKind::TimedOut.into(),
            std::io::ErrorKind::UnexpectedEof => std::io::ErrorKind::ConnectionReset.into(),
            _ => e,
        };
        Fail::Vfs(VfsError::from_io(e, &self.place))
    }

    /// Sends a call; the reply is taken with [`recv`](Self::recv).
    pub(crate) fn send(&mut self, program: Program, proc: u32, args: &[u8]) -> Result<u32, Fail> {
        let xid = self.next;
        self.next = self.next.wrapping_add(1);
        let mut w = Writer::default();
        // The record mark goes first; its length is known at the end.
        w.u32(0).u32(xid).u32(0).u32(2);
        w.u32(program.0).u32(program.1).u32(proc);
        let mut cred = Writer::default();
        cred.u32(0)
            .opaque(b"kinolune")
            .u32(self.user.uid)
            .u32(self.user.gid)
            .u32(0);
        w.u32(AUTH_SYS).opaque(&cred.0);
        w.u32(0).u32(0);
        w.fixed(args);
        let len = u32::try_from(w.0.len() - 4).map_err(|_| bad_reply())?;
        w.0[..4].copy_from_slice(&(len | LAST_FRAGMENT).to_be_bytes());
        self.stream.write_all(&w.0).map_err(|e| self.io(e))?;
        self.waiting.insert(xid);
        Ok(xid)
    }

    fn record(&mut self) -> Result<Vec<u8>, Fail> {
        let mut out = Vec::new();
        loop {
            let mut mark = [0u8; 4];
            self.stream.read_exact(&mut mark).map_err(|e| self.io(e))?;
            let mark = u32::from_be_bytes(mark);
            let len = (mark & !LAST_FRAGMENT) as usize;
            let start = out.len();
            if start + len > MAX_REPLY {
                return Err(bad_reply());
            }
            out.resize(start + len, 0);
            self.stream
                .read_exact(&mut out[start..])
                .map_err(|e| self.io(e))?;
            if mark & LAST_FRAGMENT != 0 {
                return Ok(out);
            }
        }
    }

    /// Waits for the reply to `xid`: the bytes of the result.
    pub(crate) fn recv(&mut self, xid: u32) -> Result<Vec<u8>, Fail> {
        let mut msg = loop {
            if let Some(m) = self.ready.remove(&xid) {
                break m;
            }
            let m = self.record()?;
            let got = Reader::new(&m).u32()?;
            // A reply nobody waits for belongs to an abandoned call.
            if self.waiting.remove(&got) {
                self.ready.insert(got, m);
            }
        };
        let body = self.accepted(&msg)?;
        Ok(msg.split_off(body))
    }

    /// Forgets a call: its reply is thrown away when it comes.
    pub(crate) fn abandon(&mut self, xid: u32) {
        self.waiting.remove(&xid);
        self.ready.remove(&xid);
    }

    /// Checks the reply header; the offset of the result in `msg`.
    fn accepted(&self, msg: &[u8]) -> Result<usize, Fail> {
        let mut r = Reader::new(msg);
        r.u32()?;
        if r.u32()? != 1 {
            return Err(bad_reply());
        }
        let place = &self.place;
        let fail = |kind, m: String| Fail::Vfs(VfsError::new(kind, format!("{place}: {m}")));
        if r.u32()? != 0 {
            return Err(match (r.u32()?, r.u32()?) {
                (1, 5) => fail(
                    ErrorKind::PermissionDenied,
                    "the server refuses this device: the export needs the `insecure` option \
                     or Kerberos"
                        .into(),
                ),
                (1, s) => fail(
                    ErrorKind::PermissionDenied,
                    format!("the server refuses the user number (RPC auth status {s})"),
                ),
                _ => Fail::NoVersion,
            });
        }
        r.u32()?;
        r.opaque()?;
        match r.u32()? {
            0 => Ok(r.pos()),
            1..=3 => Err(Fail::NoVersion),
            s => Err(fail(
                ErrorKind::Other,
                format!("the server refuses the request (RPC status {s})"),
            )),
        }
    }

    /// One call and its reply.
    pub(crate) fn call(
        &mut self,
        program: Program,
        proc: u32,
        args: &[u8],
    ) -> Result<Vec<u8>, Fail> {
        let xid = self.send(program, proc, args)?;
        self.recv(xid)
    }
}
