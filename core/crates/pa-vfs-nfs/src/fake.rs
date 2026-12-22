// SPDX-License-Identifier: MPL-2.0
//! A small NFS server in memory for the tests: port mapper, MOUNT, NFSv3
//! and NFSv4.0 on one port, with switches for the ways real servers differ.
//! The real servers are in `tests/servers/`.

use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

use pa_vfs::contract::{self, FixtureEntry, Harness};
use pa_vfs::{EntryKind, ErrorKind, Vfs, VfsPath};

use crate::error::{self, NOENT, NOTDIR, STALE};
use crate::proto::{MOUNT, NFS3, NFS4, PORTMAP};
use crate::rpc::Program;
use crate::xdr::{Reader, Writer};
use crate::{NfsConfig, NfsFs, Version};

/// Seconds and nanoseconds of every entry.
const TIME: (u32, u32) = (1_700_000_000, 5_000_000);
const EXPORT: &str = "/srv/media";

enum Node {
    File(Vec<u8>),
    Dir(BTreeMap<String, usize>),
    Link(String),
}

#[derive(Default)]
struct Options {
    no_v4: bool,
    no_v3: bool,
    /// Over v4 the export is not there (a server with other v4 paths).
    hidden_v4: bool,
    no_readdirplus: bool,
    /// Largest read answered, below what the server promises.
    short_reads: Option<usize>,
    /// Bytes per fragment of a reply.
    fragment: Option<usize>,
    /// Calls answered before the server hangs up.
    calls_per_connection: Option<u32>,
    /// Kerberos only.
    krb5: bool,
}

struct State {
    nodes: Vec<Node>,
    export: usize,
}

struct Fake {
    port: u16,
    state: Mutex<State>,
    options: Options,
    /// Part of every handle: a new number makes the old handles stale.
    era: AtomicU32,
    /// `BUSY` answers still to give.
    busy: AtomicU32,
    calls: AtomicU32,
}

impl State {
    fn add(&mut self, path: &str, node: Node) -> usize {
        let mut at = 0;
        let parts: Vec<_> = path.split('/').filter(|p| !p.is_empty()).collect();
        let (last, parents) = parts.split_last().expect("not the root");
        for p in parents {
            at = self.child(at, p).unwrap_or_else(|| {
                self.nodes.push(Node::Dir(BTreeMap::new()));
                let id = self.nodes.len() - 1;
                self.link(at, p, id);
                id
            });
        }
        self.nodes.push(node);
        let id = self.nodes.len() - 1;
        self.link(at, last, id);
        id
    }

    fn link(&mut self, dir: usize, name: &str, id: usize) {
        if let Node::Dir(d) = &mut self.nodes[dir] {
            d.insert(name.to_owned(), id);
        }
    }

    fn child(&self, dir: usize, name: &str) -> Option<usize> {
        match &self.nodes[dir] {
            Node::Dir(d) => d.get(name).copied(),
            _ => None,
        }
    }

    fn lookup(&self, dir: usize, name: &str) -> Result<usize, u32> {
        match &self.nodes[dir] {
            Node::Dir(d) => d.get(name).copied().ok_or(NOENT),
            _ => Err(NOTDIR),
        }
    }

    fn find(&self, path: &str) -> Result<usize, u32> {
        path.split('/')
            .filter(|p| !p.is_empty())
            .try_fold(0, |at, p| self.lookup(at, p))
    }

    fn type_and_size(&self, id: usize) -> (u32, u64) {
        match &self.nodes[id] {
            Node::File(b) => (1, b.len() as u64),
            Node::Dir(_) => (2, 4096),
            Node::Link(t) => (5, t.len() as u64),
        }
    }
}

impl Fake {
    fn start(options: Options) -> Arc<Self> {
        let mut state = State {
            nodes: vec![Node::Dir(BTreeMap::new())],
            export: 0,
        };
        let base = format!("{EXPORT}/контракт");
        state.export = 0;
        state.add(&base, Node::Dir(BTreeMap::new()));
        state.export = state.find(EXPORT).unwrap();
        for e in contract::fixture() {
            match e {
                FixtureEntry::Dir(p) => {
                    state.add(&format!("{base}/{p}"), Node::Dir(BTreeMap::new()))
                }
                FixtureEntry::File(p, b) => state.add(&format!("{base}/{p}"), Node::File(b)),
            };
        }
        for (name, target) in [
            ("to-file", "контракт/sample.bin"),
            ("to-dir", "./контракт/dir/"),
            ("absolute", "/srv/media/контракт/dir/nested.txt"),
            ("up", "контракт/dir/sub/../../dir"),
            ("chain", "to-dir/../sample.bin"),
            ("dangling", "nowhere/at/all"),
            ("outside", "/etc/passwd"),
            ("above", "../../../../srv/media/контракт"),
            ("loop", "loop"),
        ] {
            state.add(
                &format!("{EXPORT}/links/{name}"),
                Node::Link(match name {
                    // Relative targets start in `links`.
                    "to-file" | "to-dir" | "up" => format!("../{target}"),
                    _ => target.to_owned(),
                }),
            );
        }
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let fake = Arc::new(Self {
            port: listener.local_addr().unwrap().port(),
            state: Mutex::new(state),
            options,
            era: AtomicU32::new(1),
            busy: AtomicU32::new(0),
            calls: AtomicU32::new(0),
        });
        let server = Arc::clone(&fake);
        std::thread::spawn(move || {
            for s in listener.incoming().flatten() {
                let server = Arc::clone(&server);
                std::thread::spawn(move || server.serve(s));
            }
        });
        fake
    }

    fn config(&self) -> NfsConfig {
        let mut c = NfsConfig::new("127.0.0.1")
            .with_port(self.port)
            .with_portmap_port(self.port)
            .with_root(EXPORT);
        c.timeout = std::time::Duration::from_secs(5);
        c
    }

    fn fs(&self, version: Version) -> NfsFs {
        NfsFs::new(self.config().with_version(version)).unwrap()
    }

    fn serve(&self, mut s: TcpStream) {
        let mut answered = 0;
        loop {
            let mut mark = [0u8; 4];
            if s.read_exact(&mut mark).is_err() {
                return;
            }
            let mut msg = vec![0; (u32::from_be_bytes(mark) & 0x7fff_ffff) as usize];
            s.read_exact(&mut msg).unwrap();
            self.calls.fetch_add(1, Ordering::Relaxed);
            let reply = self.reply(&msg);
            let size = self.options.fragment.unwrap_or(usize::MAX);
            let count = reply.chunks(size).count();
            for (i, part) in reply.chunks(size).enumerate() {
                let last = if i + 1 == count { 1 << 31 } else { 0 };
                let mark = (part.len() as u32 | last).to_be_bytes();
                if s.write_all(&[&mark, part].concat()).is_err() {
                    return;
                }
            }
            answered += 1;
            if self.options.calls_per_connection == Some(answered) {
                return;
            }
        }
    }

    fn reply(&self, msg: &[u8]) -> Vec<u8> {
        let mut r = Reader::new(msg);
        let xid = r.u32().unwrap();
        assert_eq!((r.u32().unwrap(), r.u32().unwrap()), (0, 2));
        let program = Program(r.u32().unwrap(), r.u32().unwrap());
        let proc = r.u32().unwrap();
        assert_eq!(r.u32().unwrap(), 1, "AUTH_SYS");
        let cred = r.opaque().unwrap();
        let mut c = Reader::new(cred);
        c.u32().unwrap();
        assert_eq!(c.opaque().unwrap(), b"kinolune");
        r.u32().unwrap();
        r.opaque().unwrap();
        let mut w = Writer::default();
        w.u32(xid).u32(1).u32(0).u32(0).u32(0);
        let missing = (program == NFS4 && self.options.no_v4)
            || (program == NFS3 && self.options.no_v3)
            || (program == MOUNT && self.options.no_v3);
        if missing {
            w.u32(2).u32(2).u32(3);
            return w.0;
        }
        w.u32(0);
        if program == PORTMAP {
            w.u32(self.port.into());
        } else if program == MOUNT {
            self.mount(proc, &mut r, &mut w);
        } else if program == NFS3 {
            self.v3(proc, &mut r, &mut w);
        } else {
            self.v4(&mut r, &mut w);
        }
        w.0
    }

    fn handle(&self, id: usize) -> Vec<u8> {
        let mut w = Writer::default();
        w.u32(self.era.load(Ordering::Relaxed)).u32(id as u32);
        w.0
    }

    fn id(&self, r: &mut Reader<'_>) -> Result<usize, u32> {
        let mut h = Reader::new(r.opaque().unwrap());
        if h.u32().unwrap() != self.era.load(Ordering::Relaxed) {
            return Err(STALE);
        }
        Ok(h.u32().unwrap() as usize)
    }

    fn take_busy(&self) -> bool {
        self.busy
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |n| n.checked_sub(1))
            .is_ok()
    }

    fn mount(&self, proc: u32, r: &mut Reader<'_>, w: &mut Writer) {
        let state = self.state.lock().unwrap();
        if proc == 5 {
            w.u32(1).opaque(EXPORT.as_bytes());
            w.u32(1).opaque(b"192.168.0.0/16").u32(0);
            w.u32(0);
            return;
        }
        let path = String::from_utf8(r.opaque().unwrap().to_vec()).unwrap();
        // Only the export itself, as strict servers do.
        if path != EXPORT {
            w.u32(error::ACCES);
            return;
        }
        w.u32(0).opaque(&self.handle(state.export));
        w.u32(1).u32(if self.options.krb5 { 390_003 } else { 1 });
    }

    fn attr3(state: &State, id: usize, w: &mut Writer) {
        let (t, size) = state.type_and_size(id);
        w.u32(t).u32(0o755).u32(1).u32(0).u32(0).u64(size).u64(size);
        w.u64(0).u64(1).u64(id as u64).u64(0);
        w.u32(TIME.0).u32(TIME.1).u64(0);
    }

    fn v3(&self, proc: u32, r: &mut Reader<'_>, w: &mut Writer) {
        let state = self.state.lock().unwrap();
        let start = w.0.len();
        w.u32(0);
        let fail = |w: &mut Writer, s: u32| {
            w.0.truncate(start);
            w.u32(s).u32(0);
        };
        if self.take_busy() {
            return fail(w, error::DELAY);
        }
        let id = match self.id(r) {
            Ok(id) => id,
            Err(s) => return fail(w, s),
        };
        match proc {
            1 => Self::attr3(&state, id, w),
            3 => {
                let name = String::from_utf8(r.opaque().unwrap().to_vec()).unwrap();
                match state.lookup(id, &name) {
                    Ok(c) => {
                        w.opaque(&self.handle(c)).u32(1);
                        Self::attr3(&state, c, w);
                        w.u32(0);
                    }
                    Err(s) => fail(w, s),
                }
            }
            5 => {
                let Node::Link(t) = &state.nodes[id] else {
                    return fail(w, error::INVAL);
                };
                w.u32(0).opaque(t.as_bytes());
            }
            6 => {
                let (offset, len) = (r.u64().unwrap(), r.u32().unwrap());
                let (data, eof) = self.slice(&state, id, offset, len);
                w.u32(0)
                    .u32(data.len() as u32)
                    .u32(eof.into())
                    .opaque(&data);
            }
            16 | 17 => {
                let plus = proc == 17;
                if plus && self.options.no_readdirplus {
                    return fail(w, error::NOTSUPP);
                }
                let cookie = r.u64().unwrap();
                r.u64().unwrap();
                let Node::Dir(d) = &state.nodes[id] else {
                    return fail(w, NOTDIR);
                };
                w.u32(0).u64(7);
                let mut names: Vec<_> = vec![(".", id), ("..", id)];
                names.extend(d.iter().map(|(n, c)| (n.as_str(), *c)));
                // Two entries a page.
                for (i, (name, c)) in names.iter().enumerate().skip(cookie as usize).take(2) {
                    w.u32(1).u64(*c as u64).opaque(name.as_bytes());
                    w.u64(i as u64 + 1);
                    if plus {
                        w.u32(1);
                        Self::attr3(&state, *c, w);
                        w.u32(1).opaque(&self.handle(*c));
                    }
                }
                w.u32(0).u32((cookie as usize + 2 >= names.len()).into());
            }
            19 => {
                w.u32(0).u32(64 * 1024);
            }
            p => panic!("NFSv3 procedure {p}"),
        }
    }

    fn slice(&self, state: &State, id: usize, offset: u64, len: u32) -> (Vec<u8>, bool) {
        let Node::File(b) = &state.nodes[id] else {
            panic!("read of a folder");
        };
        let from = (offset as usize).min(b.len());
        let len = (len as usize).min(self.options.short_reads.unwrap_or(usize::MAX));
        let to = (from + len).min(b.len());
        (b[from..to].to_vec(), to == b.len())
    }

    /// Values of the attributes in `want`, in the order of their numbers.
    fn attrs4(&self, state: &State, id: usize, want: u64, w: &mut Writer) {
        let (t, size) = state.type_and_size(id);
        let mut v = Writer::default();
        let mut set = 0u64;
        for a in (0..64).filter(|a| want >> a & 1 == 1) {
            match a {
                1 => v.u32(t),
                4 => v.u64(size),
                11 => v.u32(0),
                19 => v.opaque(&self.handle(id)),
                30 => v.u64(64 * 1024),
                53 => v.u64(TIME.0.into()).u32(TIME.1),
                _ => continue,
            };
            set |= 1 << a;
        }
        w.u32(2)
            .u32(set as u32)
            .u32((set >> 32) as u32)
            .opaque(&v.0);
    }

    fn v4(&self, r: &mut Reader<'_>, w: &mut Writer) {
        let state = self.state.lock().unwrap();
        r.opaque().unwrap();
        assert_eq!(r.u32().unwrap(), 0, "minor version");
        let ops = r.u32().unwrap();
        let mut out = Writer::default();
        let mut current = 0;
        let mut failed = 0;
        let mut done = 0;
        let want = |r: &mut Reader<'_>| {
            let words = r.u32().unwrap();
            (0..words).fold(0u64, |v, i| v | u64::from(r.u32().unwrap()) << (32 * i))
        };
        for _ in 0..ops {
            let op = r.u32().unwrap();
            done += 1;
            out.u32(op);
            let at = out.0.len();
            out.u32(0);
            let result: Result<(), u32> = match op {
                _ if self.take_busy() => Err(error::DELAY),
                9 => {
                    let want = want(r);
                    self.attrs4(&state, current, want, &mut out);
                    Ok(())
                }
                10 => {
                    out.opaque(&self.handle(current));
                    Ok(())
                }
                15 => {
                    let name = String::from_utf8(r.opaque().unwrap().to_vec()).unwrap();
                    let hidden = self.options.hidden_v4 && name == "srv";
                    let found = if hidden {
                        Err(NOENT)
                    } else {
                        state.lookup(current, &name)
                    };
                    found.map(|c| current = c)
                }
                22 => self.id(r).map(|c| current = c),
                24 => {
                    current = 0;
                    Ok(())
                }
                25 => {
                    assert_eq!(r.u64().unwrap() & r.u64().unwrap(), u64::MAX);
                    let (offset, len) = (r.u64().unwrap(), r.u32().unwrap());
                    let (data, eof) = self.slice(&state, current, offset, len);
                    out.u32(eof.into()).opaque(&data);
                    Ok(())
                }
                26 => {
                    let cookie = r.u64().unwrap();
                    r.skip(16).unwrap();
                    let want = want(r);
                    match &state.nodes[current] {
                        Node::Dir(d) => {
                            out.u64(9);
                            // Cookies 1 and 2 are reserved.
                            let from = (cookie as usize).saturating_sub(2);
                            for (i, (name, c)) in d.iter().enumerate().skip(from).take(2) {
                                out.u32(1).u64(i as u64 + 3).opaque(name.as_bytes());
                                self.attrs4(&state, *c, want, &mut out);
                            }
                            out.u32(0).u32((from + 2 >= d.len()).into());
                            Ok(())
                        }
                        _ => Err(NOTDIR),
                    }
                }
                27 => match &state.nodes[current] {
                    Node::Link(t) => {
                        out.opaque(t.as_bytes());
                        Ok(())
                    }
                    _ => Err(error::INVAL),
                },
                op => panic!("NFSv4 operation {op}"),
            };
            if let Err(s) = result {
                out.0.truncate(at);
                out.u32(s);
                failed = s;
                break;
            }
        }
        w.u32(failed).opaque(b"").u32(done).fixed(&out.0);
    }
}

fn path(p: &str) -> VfsPath {
    VfsPath::parse(p).unwrap()
}

fn read_all(fs: &NfsFs, p: &str) -> Vec<u8> {
    let f = fs.open(&path(p)).unwrap();
    let mut out = vec![0; f.size() as usize];
    f.read_exact_at(0, &mut out).unwrap();
    out
}

fn against(options: Options, version: Version) -> Harness {
    Harness::new(Fake::start(options).fs(version), path("/контракт"))
}

mod v3 {
    use super::*;
    pa_vfs::vfs_contract_tests!(|| against(Options::default(), Version::V3));
}

mod v4 {
    use super::*;
    pa_vfs::vfs_contract_tests!(|| against(Options::default(), Version::V4));
}

#[test]
fn servers_with_short_reads_and_split_replies() {
    for version in [Version::V3, Version::V4] {
        let h = against(
            Options {
                short_reads: Some(10_000),
                fragment: Some(777),
                no_readdirplus: true,
                ..Options::default()
            },
            version,
        );
        contract::run_all(&*h.vfs, &h.base);
    }
}

#[test]
fn a_server_that_hangs_up_is_called_again() {
    for version in [Version::V3, Version::V4] {
        let h = against(
            Options {
                calls_per_connection: Some(30),
                ..Options::default()
            },
            version,
        );
        contract::run_all(&*h.vfs, &h.base);
    }
}

#[test]
fn links_are_followed_inside_the_export() {
    let fake = Fake::start(Options::default());
    for version in [Version::V3, Version::V4] {
        let fs = fake.fs(version);
        let sample = contract::sample_bytes();
        assert_eq!(read_all(&fs, "/links/to-file"), sample, "{version:?}");
        assert_eq!(
            read_all(&fs, "/links/to-dir/nested.txt"),
            contract::NESTED_CONTENT
        );
        assert_eq!(
            read_all(&fs, "/links/up/nested.txt"),
            contract::NESTED_CONTENT
        );
        assert_eq!(read_all(&fs, "/links/absolute"), contract::NESTED_CONTENT);
        // `..` after a link goes to the parent of its target.
        assert_eq!(read_all(&fs, "/links/chain"), sample);
        let kinds: BTreeMap<_, _> = fs
            .list(&path("/links"))
            .unwrap()
            .into_iter()
            .map(|e| (e.name, e.metadata.kind))
            .collect();
        for (name, kind) in [
            ("to-file", EntryKind::File),
            ("to-dir", EntryKind::Dir),
            ("dangling", EntryKind::Other),
            ("outside", EntryKind::Other),
            ("loop", EntryKind::Other),
        ] {
            assert_eq!(kinds[name], kind, "{version:?} {name}");
            assert_eq!(
                fs.stat(&path(&format!("/links/{name}"))).unwrap().kind,
                kind,
                "{version:?} {name}"
            );
        }
        // Over v3 nothing above the export can be read.
        let above = if version == Version::V3 {
            EntryKind::Other
        } else {
            EntryKind::Dir
        };
        assert_eq!(kinds["above"], above);
        // A broken link inside a path is a missing path.
        let e = fs.stat(&path("/links/dangling/x")).unwrap_err();
        assert_eq!(e.kind(), ErrorKind::NotFound, "{e}");
    }
}

#[test]
fn auto_takes_the_version_the_server_has() {
    for (options, what) in [
        (Options::default(), "both"),
        (
            Options {
                no_v4: true,
                ..Options::default()
            },
            "v3 only",
        ),
        (
            Options {
                no_v3: true,
                ..Options::default()
            },
            "v4 only",
        ),
        (
            Options {
                hidden_v4: true,
                ..Options::default()
            },
            "other v4 paths",
        ),
    ] {
        let fs = Fake::start(options).fs(Version::Auto);
        assert!(fs.stat(&path("/контракт")).unwrap().is_dir(), "{what}");
    }
}

#[test]
fn a_folder_inside_an_export_is_a_root() {
    let fake = Fake::start(Options::default());
    for version in [Version::V3, Version::V4] {
        let c = fake
            .config()
            .with_version(version)
            .with_root("srv/media/контракт/dir/");
        let fs = NfsFs::new(c).unwrap();
        assert_eq!(read_all(&fs, "/nested.txt"), contract::NESTED_CONTENT);
    }
    let up = fake.config().with_root("/srv/../etc");
    assert_eq!(NfsFs::new(up).unwrap_err().kind(), ErrorKind::InvalidPath);
}

#[test]
fn the_server_root_lists_the_exports_over_v4_and_names_them_over_v3() {
    let fake = Fake::start(Options::default());
    let at = |v| NfsFs::new(fake.config().with_version(v).with_root("")).unwrap();
    let names: Vec<_> = at(Version::V4)
        .list(&VfsPath::root())
        .unwrap()
        .into_iter()
        .map(|e| e.name)
        .collect();
    assert_eq!(names, ["srv"]);
    let e = at(Version::V3).list(&VfsPath::root()).unwrap_err();
    assert_eq!(e.kind(), ErrorKind::NotFound);
    assert!(e.message().contains(EXPORT), "{e}");
}

#[test]
fn a_missing_export_is_refused_with_the_list_of_exports() {
    let fake = Fake::start(Options::default());
    let fs = NfsFs::new(fake.config().with_root("/volume1")).unwrap();
    let e = fs.stat(&VfsPath::root()).unwrap_err();
    assert_eq!(e.kind(), ErrorKind::PermissionDenied);
    assert!(e.message().contains(EXPORT), "{e}");
}

#[test]
fn a_kerberos_export_is_refused_with_a_reason() {
    let fake = Fake::start(Options {
        krb5: true,
        ..Options::default()
    });
    let e = fake.fs(Version::V3).stat(&VfsPath::root()).unwrap_err();
    assert_eq!(e.kind(), ErrorKind::PermissionDenied);
    assert!(e.message().contains("Kerberos"), "{e}");
}

#[test]
fn new_handles_after_the_export_was_made_anew() {
    let fake = Fake::start(Options::default());
    for version in [Version::V3, Version::V4] {
        let fs = fake.fs(version);
        let f = fs.open(&path("/контракт/sample.bin")).unwrap();
        let mut buf = [0; 100];
        f.read_exact_at(0, &mut buf).unwrap();
        fs.list(&path("/контракт/dir")).unwrap();
        fake.era.fetch_add(1, Ordering::Relaxed);
        let far = 200_000;
        f.read_exact_at(far, &mut buf).unwrap();
        assert_eq!(buf[..], contract::sample_bytes()[far as usize..][..100]);
        assert_eq!(fs.list(&path("/контракт/dir")).unwrap().len(), 2);
    }
}

#[test]
fn a_busy_server_is_asked_again() {
    let fake = Fake::start(Options::default());
    for version in [Version::V3, Version::V4] {
        let fs = fake.fs(version);
        fs.stat(&VfsPath::root()).unwrap();
        fake.busy.store(2, Ordering::Relaxed);
        fs.stat(&path("/контракт/sample.bin")).unwrap();
        let f = fs.open(&path("/контракт/sample.bin")).unwrap();
        fake.busy.store(2, Ordering::Relaxed);
        f.read_exact_at(0, &mut [0; 100]).unwrap();
    }
}

#[test]
fn sequential_reads_share_requests_and_known_folders_cost_nothing() {
    let fake = Fake::start(Options::default());
    let fs = fake.fs(Version::V3);
    let f = fs.open(&path("/контракт/sample.bin")).unwrap();
    let before = fake.calls.load(Ordering::Relaxed);
    let want = contract::sample_bytes();
    let mut got = Vec::new();
    let mut buf = [0; 4096];
    loop {
        let n = f.read_at(got.len() as u64, &mut buf).unwrap();
        if n == 0 {
            break;
        }
        got.extend_from_slice(&buf[..n]);
    }
    assert!(got == want);
    let calls = fake.calls.load(Ordering::Relaxed) - before;
    assert_eq!(calls as usize, want.len().div_ceil(64 * 1024));

    let before = fake.calls.load(Ordering::Relaxed);
    fs.stat(&path("/контракт/dir/nested.txt")).unwrap();
    fs.stat(&path("/контракт/dir/nested.txt")).unwrap();
    // `dir` and the file, then the file alone.
    assert_eq!(fake.calls.load(Ordering::Relaxed) - before, 3);
}

#[test]
fn a_dead_server_is_unavailable() {
    let port = TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    let mut c = NfsConfig::new("127.0.0.1")
        .with_port(port)
        .with_portmap_port(port);
    c.timeout = std::time::Duration::from_secs(3);
    let e = NfsFs::new(c).unwrap().stat(&VfsPath::root()).unwrap_err();
    assert!(e.kind().is_transient(), "{e}");
}
