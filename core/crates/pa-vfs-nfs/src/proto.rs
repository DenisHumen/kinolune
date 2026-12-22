// SPDX-License-Identifier: MPL-2.0
//! The requests this backend needs, over NFSv3 (RFC 1813) and NFSv4.0
//! (RFC 7530), and the MOUNT and port mapper calls of v3.

use std::sync::Arc;

use crate::error::{BAD_COOKIE, Fail, NOTSUPP, bad_reply};
use crate::rpc::{Program, Rpc};
use crate::xdr::{Reader, Writer};

pub(crate) const PORTMAP: Program = Program(100_000, 2);
pub(crate) const MOUNT: Program = Program(100_005, 3);
pub(crate) const NFS3: Program = Program(100_003, 3);
pub(crate) const NFS4: Program = Program(100_003, 4);

/// Bytes of names and attributes asked for in one page of a listing.
const LIST_BYTES: u32 = 64 * 1024;
/// More entries than any real folder has: a server that never ends a
/// listing must not fill the memory.
const MAX_ENTRIES: usize = 1_000_000;

/// A file handle.
pub(crate) type Fh = Arc<[u8]>;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Kind {
    File,
    Dir,
    Link,
    Other,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Attr {
    pub(crate) kind: Kind,
    pub(crate) size: u64,
    pub(crate) modified_ms: Option<i64>,
}

/// An entry of a listing; the server may leave out the handle and the
/// attributes.
pub(crate) struct Listed {
    pub(crate) name: Vec<u8>,
    pub(crate) fh: Option<Fh>,
    pub(crate) attr: Option<Attr>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Ver {
    V3,
    V4,
}

fn kind_of(t: u32) -> Kind {
    match t {
        1 => Kind::File,
        2 => Kind::Dir,
        5 => Kind::Link,
        _ => Kind::Other,
    }
}

/// Unix time to milliseconds; `None` for zero, negative and absurd times.
fn millis(secs: i64, nanos: u32) -> Option<i64> {
    secs.checked_mul(1000)?
        .checked_add(i64::from(nanos / 1_000_000))
        .filter(|&ms| ms > 0)
}

fn status(r: &mut Reader<'_>) -> Result<(), Fail> {
    match r.u32()? {
        0 => Ok(()),
        s => Err(Fail::Status(s)),
    }
}

fn handle(r: &mut Reader<'_>) -> Result<Fh, Fail> {
    let b = r.opaque()?;
    if b.is_empty() || b.len() > 128 {
        return Err(bad_reply());
    }
    Ok(b.into())
}

// ---- NFSv3 -------------------------------------------------------------

fn attr3(r: &mut Reader<'_>) -> Result<Attr, Fail> {
    let kind = kind_of(r.u32()?);
    // mode, nlink, uid, gid
    r.skip(16)?;
    let size = r.u64()?;
    // used, rdev, fsid, fileid, atime
    r.skip(8 + 8 + 8 + 8 + 8)?;
    let (secs, nanos) = (r.u32()?, r.u32()?);
    // ctime
    r.skip(8)?;
    Ok(Attr {
        kind,
        size,
        modified_ms: millis(i64::from(secs), nanos),
    })
}

fn post_op_attr(r: &mut Reader<'_>) -> Result<Option<Attr>, Fail> {
    r.bool()?.then(|| attr3(r)).transpose()
}

// ---- NFSv4 -------------------------------------------------------------

const OP_GETATTR: u32 = 9;
const OP_GETFH: u32 = 10;
const OP_LOOKUP: u32 = 15;
const OP_PUTFH: u32 = 22;
const OP_PUTROOTFH: u32 = 24;
const OP_READ: u32 = 25;
const OP_READDIR: u32 = 26;
const OP_READLINK: u32 = 27;

const ATTR_TYPE: u32 = 1;
const ATTR_SIZE: u32 = 4;
const ATTR_RDATTR_ERROR: u32 = 11;
const ATTR_FILEHANDLE: u32 = 19;
const ATTR_MAXREAD: u32 = 30;
const ATTR_TIME_MODIFY: u32 = 53;

/// Builds a `COMPOUND`.
struct Compound {
    ops: u32,
    body: Writer,
}

impl Compound {
    fn new() -> Self {
        Self {
            ops: 0,
            body: Writer::default(),
        }
    }

    fn op(&mut self, code: u32) -> &mut Writer {
        self.ops += 1;
        self.body.u32(code)
    }

    fn at(fh: &Fh) -> Self {
        let mut c = Self::new();
        c.op(OP_PUTFH).opaque(fh);
        c
    }

    fn getattr(&mut self, attrs: &[u32]) {
        bitmap(self.op(OP_GETATTR), attrs);
    }

    fn args(&self) -> Vec<u8> {
        let mut w = Writer::default();
        // No tag, minor version 0.
        w.opaque(b"").u32(0).u32(self.ops).fixed(&self.body.0);
        w.0
    }

    fn call(&self, rpc: &mut Rpc) -> Result<Vec<u8>, Fail> {
        rpc.call(NFS4, 1, &self.args())
    }
}

fn bitmap(w: &mut Writer, attrs: &[u32]) {
    let mut words = [0u32; 2];
    for a in attrs {
        words[(a / 32) as usize] |= 1 << (a % 32);
    }
    w.u32(2).u32(words[0]).u32(words[1]);
}

/// The start of a `COMPOUND` reply. A failed operation fails the whole.
fn compound(r: &mut Reader<'_>) -> Result<(), Fail> {
    status(r)?;
    r.opaque()?;
    r.u32()?;
    Ok(())
}

/// The header of the next operation's result.
fn result_of(r: &mut Reader<'_>, code: u32) -> Result<(), Fail> {
    if r.u32()? != code {
        return Err(bad_reply());
    }
    status(r)
}

/// Attributes asked for by this backend, as far as the server has them.
#[derive(Default)]
struct Attrs4 {
    kind: Option<Kind>,
    size: u64,
    failed: bool,
    fh: Option<Fh>,
    max_read: Option<u64>,
    modified_ms: Option<i64>,
}

impl Attrs4 {
    fn attr(&self) -> Option<Attr> {
        self.kind.filter(|_| !self.failed).map(|kind| Attr {
            kind,
            size: self.size,
            modified_ms: self.modified_ms,
        })
    }
}

fn attrs4(r: &mut Reader<'_>) -> Result<Attrs4, Fail> {
    let words = r.u32()?;
    if words > 8 {
        return Err(bad_reply());
    }
    let mut set = Vec::new();
    for w in 0..words {
        let bits = r.u32()?;
        set.extend((0..32).filter(|b| (bits >> b) & 1 == 1).map(|b| w * 32 + b));
    }
    let mut r = Reader::new(r.opaque()?);
    let mut out = Attrs4::default();
    // The values come in the order of the attribute numbers.
    for a in set {
        match a {
            ATTR_TYPE => out.kind = Some(kind_of(r.u32()?)),
            ATTR_SIZE => out.size = r.u64()?,
            ATTR_RDATTR_ERROR => out.failed = r.u32()? != 0,
            ATTR_FILEHANDLE => out.fh = Some(handle(&mut r)?),
            ATTR_MAXREAD => out.max_read = Some(r.u64()?),
            ATTR_TIME_MODIFY => {
                let secs = r.u64()?.cast_signed();
                out.modified_ms = millis(secs, r.u32()?);
            }
            // Not asked for, so its length is unknown.
            _ => return Err(bad_reply()),
        }
    }
    Ok(out)
}

const STAT: &[u32] = &[ATTR_TYPE, ATTR_SIZE, ATTR_TIME_MODIFY];

/// The server root over v4 and the largest read the server does.
pub(crate) fn root4(rpc: &mut Rpc) -> Result<(Fh, Option<u64>), Fail> {
    let mut c = Compound::new();
    c.op(OP_PUTROOTFH);
    c.op(OP_GETFH);
    c.getattr(&[ATTR_TYPE, ATTR_MAXREAD]);
    let reply = c.call(rpc)?;
    let mut r = Reader::new(&reply);
    compound(&mut r)?;
    result_of(&mut r, OP_PUTROOTFH)?;
    result_of(&mut r, OP_GETFH)?;
    let fh = handle(&mut r)?;
    result_of(&mut r, OP_GETATTR)?;
    Ok((fh, attrs4(&mut r)?.max_read))
}

// ---- both versions -----------------------------------------------------

pub(crate) fn getattr(rpc: &mut Rpc, ver: Ver, fh: &Fh) -> Result<Attr, Fail> {
    match ver {
        Ver::V3 => {
            let reply = rpc.call(NFS3, 1, &Writer::default().opaque(fh).0)?;
            let mut r = Reader::new(&reply);
            status(&mut r)?;
            attr3(&mut r)
        }
        Ver::V4 => {
            let mut c = Compound::at(fh);
            c.getattr(STAT);
            let reply = c.call(rpc)?;
            let mut r = Reader::new(&reply);
            compound(&mut r)?;
            result_of(&mut r, OP_PUTFH)?;
            result_of(&mut r, OP_GETATTR)?;
            attrs4(&mut r)?.attr().ok_or_else(bad_reply)
        }
    }
}

pub(crate) fn lookup(rpc: &mut Rpc, ver: Ver, dir: &Fh, name: &str) -> Result<(Fh, Attr), Fail> {
    match ver {
        Ver::V3 => {
            let reply = rpc.call(
                NFS3,
                3,
                &Writer::default().opaque(dir).opaque(name.as_bytes()).0,
            )?;
            let mut r = Reader::new(&reply);
            status(&mut r)?;
            let fh = handle(&mut r)?;
            let attr = match post_op_attr(&mut r)? {
                Some(a) => a,
                None => getattr(rpc, ver, &fh)?,
            };
            Ok((fh, attr))
        }
        Ver::V4 => {
            let mut c = Compound::at(dir);
            c.op(OP_LOOKUP).opaque(name.as_bytes());
            c.op(OP_GETFH);
            c.getattr(STAT);
            let reply = c.call(rpc)?;
            let mut r = Reader::new(&reply);
            compound(&mut r)?;
            result_of(&mut r, OP_PUTFH)?;
            result_of(&mut r, OP_LOOKUP)?;
            result_of(&mut r, OP_GETFH)?;
            let fh = handle(&mut r)?;
            result_of(&mut r, OP_GETATTR)?;
            Ok((fh, attrs4(&mut r)?.attr().ok_or_else(bad_reply)?))
        }
    }
}

/// The target of a symbolic link.
pub(crate) fn readlink(rpc: &mut Rpc, ver: Ver, fh: &Fh) -> Result<Vec<u8>, Fail> {
    match ver {
        Ver::V3 => {
            let reply = rpc.call(NFS3, 5, &Writer::default().opaque(fh).0)?;
            let mut r = Reader::new(&reply);
            status(&mut r)?;
            post_op_attr(&mut r)?;
            Ok(r.opaque()?.to_vec())
        }
        Ver::V4 => {
            let mut c = Compound::at(fh);
            c.op(OP_READLINK);
            let reply = c.call(rpc)?;
            let mut r = Reader::new(&reply);
            compound(&mut r)?;
            result_of(&mut r, OP_PUTFH)?;
            result_of(&mut r, OP_READLINK)?;
            Ok(r.opaque()?.to_vec())
        }
    }
}

/// Where the next page of a listing starts.
#[derive(Default, Clone, Copy)]
struct Cursor {
    cookie: u64,
    verifier: [u8; 8],
}

/// One page; `None` instead of a cursor at the end.
type Page = (Vec<Listed>, Option<Cursor>);

fn page3(rpc: &mut Rpc, dir: &Fh, at: Cursor, plus: bool) -> Result<Page, Fail> {
    let mut w = Writer::default();
    w.opaque(dir).u64(at.cookie).fixed(&at.verifier);
    if plus {
        w.u32(LIST_BYTES / 4);
    }
    w.u32(LIST_BYTES);
    let reply = rpc.call(NFS3, if plus { 17 } else { 16 }, &w.0)?;
    let mut r = Reader::new(&reply);
    status(&mut r)?;
    post_op_attr(&mut r)?;
    let mut next = Cursor {
        cookie: at.cookie,
        verifier: r.u64()?.to_be_bytes(),
    };
    let mut out = Vec::new();
    while r.bool()? {
        r.u64()?;
        let name = r.opaque()?.to_vec();
        next.cookie = r.u64()?;
        let (mut attr, mut fh) = (None, None);
        if plus {
            attr = post_op_attr(&mut r)?;
            fh = r.bool()?.then(|| handle(&mut r)).transpose()?;
        }
        out.push(Listed { name, fh, attr });
    }
    Ok((out, (!r.bool()?).then_some(next)))
}

fn page4(rpc: &mut Rpc, dir: &Fh, at: Cursor) -> Result<Page, Fail> {
    let mut c = Compound::at(dir);
    let w = c.op(OP_READDIR);
    w.u64(at.cookie)
        .fixed(&at.verifier)
        .u32(LIST_BYTES / 4)
        .u32(LIST_BYTES);
    bitmap(
        w,
        &[
            ATTR_TYPE,
            ATTR_SIZE,
            ATTR_RDATTR_ERROR,
            ATTR_FILEHANDLE,
            ATTR_TIME_MODIFY,
        ],
    );
    let reply = c.call(rpc)?;
    let mut r = Reader::new(&reply);
    compound(&mut r)?;
    result_of(&mut r, OP_PUTFH)?;
    result_of(&mut r, OP_READDIR)?;
    let mut next = Cursor {
        cookie: at.cookie,
        verifier: r.u64()?.to_be_bytes(),
    };
    let mut out = Vec::new();
    while r.bool()? {
        next.cookie = r.u64()?;
        let name = r.opaque()?.to_vec();
        let a = attrs4(&mut r)?;
        out.push(Listed {
            name,
            attr: a.attr(),
            fh: a.fh,
        });
    }
    Ok((out, (!r.bool()?).then_some(next)))
}

fn pages(mut page: impl FnMut(Cursor) -> Result<Page, Fail>) -> Result<Vec<Listed>, Fail> {
    let mut out = Vec::new();
    let mut at = Cursor::default();
    loop {
        let (entries, next) = page(at)?;
        out.extend(entries);
        match next {
            None => return Ok(out),
            // No progress, or a listing without end.
            Some(n) if n.cookie == at.cookie || out.len() > MAX_ENTRIES => {
                return Err(bad_reply());
            }
            Some(n) => at = n,
        }
    }
}

/// All entries of a folder, `.` and `..` included where the server sends
/// them.
pub(crate) fn readdir(rpc: &mut Rpc, ver: Ver, dir: &Fh) -> Result<Vec<Listed>, Fail> {
    let mut once = |plus: bool| match ver {
        Ver::V3 => pages(|at| page3(rpc, dir, at, plus)),
        Ver::V4 => pages(|at| page4(rpc, dir, at)),
    };
    match once(true) {
        // Servers without READDIRPLUS: names only.
        Err(Fail::Status(NOTSUPP)) if ver == Ver::V3 => once(false),
        // The folder changed while it was listed: from the start, once.
        Err(Fail::Status(BAD_COOKIE)) => once(true),
        r => r,
    }
}

/// Sends a read; the reply is taken with [`read_data`].
pub(crate) fn send_read(
    rpc: &mut Rpc,
    ver: Ver,
    fh: &Fh,
    offset: u64,
    len: u32,
) -> Result<u32, Fail> {
    match ver {
        Ver::V3 => rpc.send(
            NFS3,
            6,
            &Writer::default().opaque(fh).u64(offset).u32(len).0,
        ),
        Ver::V4 => {
            let mut c = Compound::at(fh);
            // The special state id that passes by locks: no OPEN before it,
            // and unlike the all-zero one the Linux server takes it in the
            // 90 seconds after a start, too.
            c.op(OP_READ).fixed(&[0xff; 16]).u64(offset).u32(len);
            rpc.send(NFS4, 1, &c.args())
        }
    }
}

/// The bytes of a read reply and whether the file ends there.
pub(crate) fn read_data(ver: Ver, reply: &[u8]) -> Result<(&[u8], bool), Fail> {
    let mut r = Reader::new(reply);
    match ver {
        Ver::V3 => {
            status(&mut r)?;
            post_op_attr(&mut r)?;
            r.u32()?;
        }
        Ver::V4 => {
            compound(&mut r)?;
            result_of(&mut r, OP_PUTFH)?;
            result_of(&mut r, OP_READ)?;
        }
    }
    let eof = r.bool()?;
    Ok((r.opaque()?, eof))
}

/// The largest read an NFSv3 server does.
pub(crate) fn max_read3(rpc: &mut Rpc, root: &Fh) -> Result<u64, Fail> {
    let reply = rpc.call(NFS3, 19, &Writer::default().opaque(root).0)?;
    let mut r = Reader::new(&reply);
    status(&mut r)?;
    post_op_attr(&mut r)?;
    Ok(u64::from(r.u32()?))
}

// ---- port mapper and MOUNT ----------------------------------------------

/// The TCP port of the MOUNT service.
pub(crate) fn mount_port(rpc: &mut Rpc) -> Result<u16, Fail> {
    port_of(rpc, MOUNT)
}

/// The TCP port of the NFSv3 service.
pub(crate) fn nfs_port(rpc: &mut Rpc) -> Result<u16, Fail> {
    port_of(rpc, NFS3)
}

fn port_of(rpc: &mut Rpc, p: Program) -> Result<u16, Fail> {
    let mut w = Writer::default();
    // 6 is TCP.
    w.u32(p.0).u32(p.1).u32(6).u32(0);
    let reply = rpc.call(PORTMAP, 3, &w.0)?;
    match u16::try_from(Reader::new(&reply).u32()?) {
        Ok(p) if p != 0 => Ok(p),
        _ => Err(Fail::NoVersion),
    }
}

/// Asks for the handle of an exported folder.
pub(crate) fn mount(rpc: &mut Rpc, path: &str) -> Result<Fh, Fail> {
    let reply = rpc.call(MOUNT, 1, &Writer::default().opaque(path.as_bytes()).0)?;
    let mut r = Reader::new(&reply);
    status(&mut r)?;
    let fh = handle(&mut r)?;
    let flavors = r.u32()?;
    let mut usable = flavors == 0;
    for _ in 0..flavors {
        // AUTH_NONE or AUTH_SYS; the others are Kerberos.
        usable |= r.u32()? <= 1;
    }
    if usable {
        Ok(fh)
    } else {
        Err(Fail::Status(crate::error::WRONGSEC))
    }
}

/// The exported folders.
pub(crate) fn exports(rpc: &mut Rpc) -> Result<Vec<String>, Fail> {
    let reply = rpc.call(MOUNT, 5, &[])?;
    let mut r = Reader::new(&reply);
    let mut out = Vec::new();
    while r.bool()? {
        out.push(String::from_utf8_lossy(r.opaque()?).into_owned());
        while r.bool()? {
            r.opaque()?;
        }
    }
    Ok(out)
}
