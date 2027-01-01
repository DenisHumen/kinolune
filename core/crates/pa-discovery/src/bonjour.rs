// SPDX-License-Identifier: MPL-2.0
//! The system's own Bonjour over the C API `dns_sd.h` (BUG-491).
//!
//! On a real iPhone the raw multicast of `mdns-sd` needs an entitlement that
//! Apple grants by hand; without it nothing is found and nobody sees the
//! phone, while the simulator lets everything through. The system's
//! responder needs only `NSLocalNetworkUsageDescription` and the types in
//! `NSBonjourServices` ([`crate::bonjour_services`]).
//!
//! One thread owns every request. The system answers on its sockets, the
//! callbacks run on that thread and only write down what came. A request
//! that dies (the app was suspended, the person has not allowed the local
//! network yet) is made again every [`RETRY`].

use std::collections::{HashMap, HashSet};
use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::net::UnixStream;
use std::ptr;
use std::sync::mpsc::{self, Receiver, Sender, TryRecvError};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use crate::platform::{PlatformAdvertiser, PlatformBrowser, PlatformService, PlatformSink};

/// How soon a dead request is made again.
const RETRY: Duration = Duration::from_secs(2);
/// How long an instance known before a new request may stay unseen.
const STALE: Duration = Duration::from_secs(6);

/// How often an instance is looked at again when the system does not tell
/// about changes of its TXT record.
const LOOK_AGAIN: Duration = Duration::from_secs(5);

const FLAG_ADD: u32 = 0x2;
const TYPE_TXT: u16 = 16;
const CLASS_IN: u16 = 1;
const PROTOCOL_IPV4_IPV6: u32 = 0x3;
/// `kDNSServiceInterfaceIndexLocalOnly`: this machine only, for tests.
const LOCAL_ONLY: u32 = u32::MAX;

type Ref = *mut c_void;
type BrowseReply = unsafe extern "C" fn(
    Ref,
    u32,
    u32,
    i32,
    *const c_char,
    *const c_char,
    *const c_char,
    *mut c_void,
);
type ResolveReply = unsafe extern "C" fn(
    Ref,
    u32,
    u32,
    i32,
    *const c_char,
    *const c_char,
    u16,
    u16,
    *const u8,
    *mut c_void,
);
type AddrReply = unsafe extern "C" fn(
    Ref,
    u32,
    u32,
    i32,
    *const c_char,
    *const libc::sockaddr,
    u32,
    *mut c_void,
);
type QueryReply = unsafe extern "C" fn(
    Ref,
    u32,
    u32,
    i32,
    *const c_char,
    u16,
    u16,
    u16,
    *const c_void,
    u32,
    *mut c_void,
);
type RegisterReply =
    unsafe extern "C" fn(Ref, u32, i32, *const c_char, *const c_char, *const c_char, *mut c_void);

// In libSystem on every Apple platform.
unsafe extern "C" {
    fn DNSServiceRefSockFD(r: Ref) -> c_int;
    fn DNSServiceProcessResult(r: Ref) -> i32;
    fn DNSServiceRefDeallocate(r: Ref);
    fn DNSServiceBrowse(
        r: *mut Ref,
        flags: u32,
        interface: u32,
        regtype: *const c_char,
        domain: *const c_char,
        reply: BrowseReply,
        context: *mut c_void,
    ) -> i32;
    fn DNSServiceResolve(
        r: *mut Ref,
        flags: u32,
        interface: u32,
        name: *const c_char,
        regtype: *const c_char,
        domain: *const c_char,
        reply: ResolveReply,
        context: *mut c_void,
    ) -> i32;
    fn DNSServiceGetAddrInfo(
        r: *mut Ref,
        flags: u32,
        interface: u32,
        protocol: u32,
        host: *const c_char,
        reply: AddrReply,
        context: *mut c_void,
    ) -> i32;
    fn DNSServiceQueryRecord(
        r: *mut Ref,
        flags: u32,
        interface: u32,
        fullname: *const c_char,
        rrtype: u16,
        rrclass: u16,
        reply: QueryReply,
        context: *mut c_void,
    ) -> i32;
    fn DNSServiceRegister(
        r: *mut Ref,
        flags: u32,
        interface: u32,
        name: *const c_char,
        regtype: *const c_char,
        domain: *const c_char,
        host: *const c_char,
        port: u16,
        txt_len: u16,
        txt: *const c_void,
        reply: RegisterReply,
        context: *mut c_void,
    ) -> i32;
    fn DNSServiceUpdateRecord(
        r: Ref,
        record: *mut c_void,
        flags: u32,
        len: u16,
        data: *const c_void,
        ttl: u32,
    ) -> i32;
}

struct Resolved {
    fullname: String,
    host: String,
    port: u16,
    txt: Vec<u8>,
}

/// What one request has answered since it was last looked at.
#[derive(Default)]
struct Inbox {
    error: i32,
    /// An instance on an interface came (`true`) or went.
    instances: Vec<(bool, u32, String)>,
    resolved: Option<Resolved>,
    /// The TXT record now.
    txt: Option<Vec<u8>>,
    addresses: Vec<(bool, IpAddr)>,
}

/// A running request: freed together with what its callbacks write into.
struct Request {
    r: Ref,
    inbox: *mut Inbox,
}

impl Request {
    /// `start` gets the place for the reference and the context.
    fn open(start: impl FnOnce(*mut Ref, *mut c_void) -> i32) -> Result<Self, i32> {
        let inbox = Box::into_raw(Box::<Inbox>::default());
        let mut r: Ref = ptr::null_mut();
        let error = start(&raw mut r, inbox.cast());
        if error != 0 || r.is_null() {
            // SAFETY: from `into_raw` above; a request that did not start
            // never calls back.
            drop(unsafe { Box::from_raw(inbox) });
            return Err(error);
        }
        Ok(Self { r, inbox })
    }

    fn fd(&self) -> c_int {
        // SAFETY: `r` is a live reference of ours.
        unsafe { DNSServiceRefSockFD(self.r) }
    }

    /// Reads what the system sent; call it when [`Self::fd`] is readable.
    fn read(&mut self) -> Inbox {
        // SAFETY: `r` is live; the callbacks run inside this call, on this
        // thread, and nothing else borrows the inbox.
        let error = unsafe { DNSServiceProcessResult(self.r) };
        // SAFETY: the inbox lives as long as `self`.
        let mut got = std::mem::take(unsafe { &mut *self.inbox });
        if error != 0 {
            got.error = error;
        }
        got
    }
}

impl Drop for Request {
    fn drop(&mut self) {
        // SAFETY: both are ours, and no callback runs after the deallocation.
        unsafe {
            DNSServiceRefDeallocate(self.r);
            drop(Box::from_raw(self.inbox));
        }
    }
}

/// The text of a C string, empty for null.
///
/// # Safety
/// `s` is null or a valid C string.
unsafe fn text(s: *const c_char) -> String {
    if s.is_null() {
        return String::new();
    }
    // SAFETY: by the contract above.
    unsafe { CStr::from_ptr(s) }.to_string_lossy().into_owned()
}

unsafe extern "C" fn on_browse(
    _r: Ref,
    flags: u32,
    interface: u32,
    error: i32,
    name: *const c_char,
    _regtype: *const c_char,
    _domain: *const c_char,
    context: *mut c_void,
) {
    // SAFETY: the context is the inbox of the request ([`Request::open`]),
    // the strings are valid during the call.
    unsafe {
        let inbox = &mut *context.cast::<Inbox>();
        if error != 0 {
            inbox.error = error;
        } else {
            inbox
                .instances
                .push((flags & FLAG_ADD != 0, interface, text(name)));
        }
    }
}

unsafe extern "C" fn on_resolve(
    _r: Ref,
    _flags: u32,
    _interface: u32,
    error: i32,
    fullname: *const c_char,
    host: *const c_char,
    port: u16,
    txt_len: u16,
    txt: *const u8,
    context: *mut c_void,
) {
    // SAFETY: as in `on_browse`; `txt` holds `txt_len` bytes.
    unsafe {
        let inbox = &mut *context.cast::<Inbox>();
        if error != 0 {
            inbox.error = error;
            return;
        }
        let record = if txt.is_null() {
            Vec::new()
        } else {
            std::slice::from_raw_parts(txt, usize::from(txt_len)).to_vec()
        };
        inbox.resolved = Some(Resolved {
            fullname: text(fullname),
            host: text(host),
            port: u16::from_be(port),
            txt: record,
        });
    }
}

unsafe extern "C" fn on_txt(
    _r: Ref,
    flags: u32,
    _interface: u32,
    error: i32,
    _fullname: *const c_char,
    _rrtype: u16,
    _rrclass: u16,
    len: u16,
    data: *const c_void,
    _ttl: u32,
    context: *mut c_void,
) {
    // SAFETY: as in `on_browse`; `data` holds `len` bytes.
    unsafe {
        let inbox = &mut *context.cast::<Inbox>();
        if error != 0 {
            inbox.error = error;
        } else if flags & FLAG_ADD != 0 && !data.is_null() {
            let record = std::slice::from_raw_parts(data.cast::<u8>(), usize::from(len));
            inbox.txt = Some(record.to_vec());
        }
    }
}

unsafe extern "C" fn on_address(
    _r: Ref,
    flags: u32,
    _interface: u32,
    error: i32,
    _host: *const c_char,
    address: *const libc::sockaddr,
    _ttl: u32,
    context: *mut c_void,
) {
    // SAFETY: as in `on_browse`; the address is of the family it says.
    unsafe {
        let inbox = &mut *context.cast::<Inbox>();
        // No address of one of the two families is no trouble.
        if error != 0 || address.is_null() {
            return;
        }
        let ip = match c_int::from((*address).sa_family) {
            libc::AF_INET => {
                let a = ptr::read_unaligned(address.cast::<libc::sockaddr_in>());
                IpAddr::V4(Ipv4Addr::from(u32::from_be(a.sin_addr.s_addr)))
            }
            libc::AF_INET6 => {
                let a = ptr::read_unaligned(address.cast::<libc::sockaddr_in6>());
                IpAddr::V6(Ipv6Addr::from(a.sin6_addr.s6_addr))
            }
            _ => return,
        };
        // Useless without the interface.
        if matches!(ip, IpAddr::V6(v6) if v6.is_unicast_link_local()) {
            return;
        }
        inbox.addresses.push((flags & FLAG_ADD != 0, ip));
    }
}

unsafe extern "C" fn on_register(
    _r: Ref,
    _flags: u32,
    error: i32,
    _name: *const c_char,
    _regtype: *const c_char,
    _domain: *const c_char,
    context: *mut c_void,
) {
    // SAFETY: as in `on_browse`.
    unsafe { (*context.cast::<Inbox>()).error = error };
}

/// The entries of a TXT record: each is its length and `key[=value]`.
fn read_txt(mut record: &[u8]) -> Vec<(String, Option<Vec<u8>>)> {
    let mut out = Vec::new();
    while let Some((&len, rest)) = record.split_first() {
        let (entry, rest) = rest.split_at(usize::from(len).min(rest.len()));
        record = rest;
        let mut parts = entry.splitn(2, |b| *b == b'=');
        let key = String::from_utf8_lossy(parts.next().unwrap_or_default()).into_owned();
        if !key.is_empty() {
            out.push((key, parts.next().map(<[u8]>::to_vec)));
        }
    }
    out
}

fn write_txt(entries: &[(String, String)]) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    for (key, value) in entries {
        let entry = format!("{key}={value}");
        let len = u8::try_from(entry.len()).map_err(|_| format!("TXT entry too long: {key}"))?;
        out.push(len);
        out.extend_from_slice(entry.as_bytes());
    }
    if out.len() > usize::from(u16::MAX) {
        return Err("TXT record too long".into());
    }
    Ok(out)
}

fn c_string(s: &str) -> Result<CString, String> {
    CString::new(s).map_err(|_| "a zero byte in a name".into())
}

enum Command {
    Browse(CString, Arc<PlatformSink>),
    StopBrowse(CString),
    Announce(CString, CString, u16, Vec<u8>),
    Withdraw(CString, CString),
}

/// Browses and announces through the responder of the system.
pub struct SystemBonjour {
    commands: Mutex<Sender<Command>>,
    /// A byte wakes the thread; closed, it ends.
    wake: UnixStream,
}

impl SystemBonjour {
    /// Starts the thread; nothing is asked of the system yet.
    pub fn new() -> Result<Self, String> {
        Self::on(0)
    }

    /// Of this machine only: nothing goes to the network (tests).
    #[doc(hidden)]
    pub fn local_only() -> Result<Self, String> {
        Self::on(LOCAL_ONLY)
    }

    fn on(interface: u32) -> Result<Self, String> {
        let (wake, asleep) = UnixStream::pair().map_err(|e| e.to_string())?;
        for s in [&wake, &asleep] {
            s.set_nonblocking(true).map_err(|e| e.to_string())?;
        }
        let (commands, inbox) = mpsc::channel();
        thread::Builder::new()
            .name("pa-bonjour".into())
            .spawn(move || Worker::new(interface).run(&inbox, &asleep.into()))
            .map_err(|e| e.to_string())?;
        Ok(Self {
            commands: Mutex::new(commands),
            wake,
        })
    }

    fn send(&self, command: Command) -> Result<(), String> {
        self.commands
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .send(command)
            .map_err(|_| "Bonjour thread is gone".to_owned())?;
        // A full pipe wakes it as well.
        let _ = std::io::Write::write(&mut &self.wake, &[1]);
        Ok(())
    }
}

impl PlatformBrowser for SystemBonjour {
    fn start_browse(&self, service_type: String, sink: Arc<PlatformSink>) -> Result<(), String> {
        self.send(Command::Browse(c_string(&service_type)?, sink))
    }

    fn stop_browse(&self, service_type: String) {
        if let Ok(kind) = c_string(&service_type) {
            let _ = self.send(Command::StopBrowse(kind));
        }
    }
}

impl PlatformAdvertiser for SystemBonjour {
    fn announce(
        &self,
        service_type: String,
        instance: String,
        port: u16,
        txt: Vec<(String, String)>,
    ) -> Result<(), String> {
        self.send(Command::Announce(
            c_string(&service_type)?,
            c_string(&instance)?,
            port,
            write_txt(&txt)?,
        ))
    }

    fn withdraw(&self, service_type: String, instance: String) {
        if let (Ok(kind), Ok(name)) = (c_string(&service_type), c_string(&instance)) {
            let _ = self.send(Command::Withdraw(kind, name));
        }
    }
}

/// One instance somebody announces.
#[derive(Default)]
struct Instance {
    /// Interfaces it is seen on.
    seen: HashSet<u32>,
    /// Runs until it has answered.
    resolve: Option<Request>,
    /// Follows the TXT record.
    follow: Option<Request>,
    lookup: Option<Request>,
    /// The system does not follow it: when to look again.
    look_at: Option<Instant>,
    host: String,
    port: u16,
    txt: Vec<u8>,
    addresses: Vec<IpAddr>,
    /// Not seen again since the browse was made anew.
    stale: bool,
}

struct Browse {
    sink: Arc<PlatformSink>,
    request: Option<Request>,
    retry_at: Instant,
    /// When those not seen again are gone.
    sweep_at: Option<Instant>,
    instances: HashMap<String, Instance>,
}

struct Announced {
    port: u16,
    txt: Vec<u8>,
    request: Option<Request>,
    retry_at: Instant,
}

struct Worker {
    interface: u32,
    browses: HashMap<CString, Browse>,
    announced: HashMap<(CString, CString), Announced>,
}

impl Worker {
    fn new(interface: u32) -> Self {
        Self {
            interface,
            browses: HashMap::new(),
            announced: HashMap::new(),
        }
    }

    fn run(mut self, commands: &Receiver<Command>, asleep: &OwnedFd) {
        loop {
            loop {
                match commands.try_recv() {
                    Ok(c) => self.command(c),
                    Err(TryRecvError::Empty) => break,
                    Err(TryRecvError::Disconnected) => return,
                }
            }
            self.start_dead();
            self.sweep();
            let ready = self.wait(asleep);
            if !ready.is_empty() {
                self.read(&ready);
            }
        }
    }

    fn command(&mut self, command: Command) {
        let now = Instant::now();
        match command {
            Command::Browse(kind, sink) => {
                self.browses.insert(
                    kind,
                    Browse {
                        sink,
                        request: None,
                        retry_at: now,
                        sweep_at: None,
                        instances: HashMap::new(),
                    },
                );
            }
            Command::StopBrowse(kind) => {
                self.browses.remove(&kind);
            }
            Command::Announce(kind, name, port, txt) => {
                let key = (kind, name);
                if let Some(a) = self.announced.get_mut(&key)
                    && a.port == port
                    && let Some(r) = &a.request
                {
                    // SAFETY: a live registration; null is its own TXT record.
                    let error = unsafe {
                        DNSServiceUpdateRecord(
                            r.r,
                            ptr::null_mut(),
                            0,
                            len(&txt),
                            txt.as_ptr().cast(),
                            0,
                        )
                    };
                    if error == 0 {
                        a.txt = txt;
                        return;
                    }
                }
                self.announced.insert(
                    key,
                    Announced {
                        port,
                        txt,
                        request: None,
                        retry_at: now,
                    },
                );
            }
            Command::Withdraw(kind, name) => {
                self.announced.remove(&(kind, name));
            }
        }
    }

    /// Makes the requests that are missing and due.
    fn start_dead(&mut self) {
        let now = Instant::now();
        let interface = self.interface;
        for (kind, b) in &mut self.browses {
            if b.request.is_some() || b.retry_at > now {
                continue;
            }
            // SAFETY: valid strings, a callback of the right shape and the
            // context `Request` keeps alive.
            let opened = Request::open(|r, context| unsafe {
                DNSServiceBrowse(
                    r,
                    0,
                    interface,
                    kind.as_ptr(),
                    ptr::null(),
                    on_browse,
                    context,
                )
            });
            match opened {
                Ok(r) => {
                    b.request = Some(r);
                    b.sweep_at = (!b.instances.is_empty()).then(|| now + STALE);
                }
                Err(_) => b.retry_at = now + RETRY,
            }
        }
        for ((kind, name), a) in &mut self.announced {
            if a.request.is_some() || a.retry_at > now {
                continue;
            }
            // SAFETY: as above; the TXT record is copied by the call.
            let opened = Request::open(|r, context| unsafe {
                DNSServiceRegister(
                    r,
                    0,
                    interface,
                    name.as_ptr(),
                    kind.as_ptr(),
                    ptr::null(),
                    ptr::null(),
                    a.port.to_be(),
                    len(&a.txt),
                    a.txt.as_ptr().cast(),
                    on_register,
                    context,
                )
            });
            match opened {
                Ok(r) => a.request = Some(r),
                Err(_) => a.retry_at = now + RETRY,
            }
        }
    }

    /// Those not seen again after a new browse are gone; those the system
    /// does not follow are looked at again.
    fn sweep(&mut self) {
        let now = Instant::now();
        let interface = self.interface;
        for (kind, b) in &mut self.browses {
            for (name, i) in &mut b.instances {
                if i.look_at.is_some_and(|at| at <= now) {
                    i.look_at = None;
                    i.resolve = resolve(kind, name, interface);
                }
            }
        }
        for b in self.browses.values_mut() {
            if b.sweep_at.is_none_or(|at| at > now) {
                continue;
            }
            b.sweep_at = None;
            let sink = &b.sink;
            b.instances.retain(|name, i| {
                if i.stale {
                    sink.service_lost(name.clone());
                }
                !i.stale
            });
        }
    }

    fn requests(&self) -> impl Iterator<Item = &Request> {
        self.browses
            .values()
            .flat_map(|b| {
                b.request.iter().chain(
                    b.instances
                        .values()
                        .flat_map(|i| i.resolve.iter().chain(&i.follow).chain(&i.lookup)),
                )
            })
            .chain(self.announced.values().filter_map(|a| a.request.as_ref()))
    }

    /// Sleeps until the system answers, a command comes or something is due.
    /// Returns the readable sockets.
    fn wait(&self, asleep: &OwnedFd) -> HashSet<c_int> {
        let mut fds: Vec<libc::pollfd> = std::iter::once(asleep.as_raw_fd())
            .chain(self.requests().map(Request::fd))
            .map(|fd| libc::pollfd {
                fd,
                events: libc::POLLIN,
                revents: 0,
            })
            .collect();
        let due = self
            .browses
            .values()
            .flat_map(|b| {
                b.sweep_at
                    .into_iter()
                    .chain(b.instances.values().filter_map(|i| i.look_at))
                    .chain(b.request.is_none().then_some(b.retry_at))
            })
            .chain(
                self.announced
                    .values()
                    .filter(|a| a.request.is_none())
                    .map(|a| a.retry_at),
            )
            .min();
        let timeout = due.map_or(-1, |at| {
            let left = at.saturating_duration_since(Instant::now());
            c_int::try_from(left.as_millis() + 1).unwrap_or(c_int::MAX)
        });
        let count = libc::nfds_t::try_from(fds.len()).unwrap_or(0);
        // SAFETY: `fds` holds `count` entries.
        let n = unsafe { libc::poll(fds.as_mut_ptr(), count, timeout) };
        if n <= 0 {
            return HashSet::new();
        }
        if fds[0].revents != 0 {
            let mut buf = [0_u8; 64];
            // SAFETY: reads at most the size of `buf`; does not block.
            while unsafe { libc::read(fds[0].fd, buf.as_mut_ptr().cast(), buf.len()) } > 0 {}
        }
        fds[1..]
            .iter()
            .filter(|p| p.revents != 0)
            .map(|p| p.fd)
            .collect()
    }

    fn read(&mut self, ready: &HashSet<c_int>) {
        let retry_at = Instant::now() + RETRY;
        let interface = self.interface;
        for a in self.announced.values_mut() {
            if let Some(r) = a.request.as_mut().filter(|r| ready.contains(&r.fd()))
                && r.read().error != 0
            {
                a.request = None;
                a.retry_at = retry_at;
            }
        }
        for (kind, b) in &mut self.browses {
            for (name, i) in &mut b.instances {
                if i.read(ready, interface) {
                    b.sink.service_found(i.service(name));
                }
            }
            let Some(r) = b.request.as_mut().filter(|r| ready.contains(&r.fd())) else {
                continue;
            };
            let got = r.read();
            for (came, on, name) in got.instances {
                if came {
                    let i = b.instances.entry(name.clone()).or_default();
                    i.seen.insert(on);
                    i.stale = false;
                    // Another interface, or announced anew.
                    i.resolve = resolve(kind, &name, interface);
                } else if let Some(i) = b.instances.get_mut(&name) {
                    i.seen.remove(&on);
                    if i.seen.is_empty() {
                        b.instances.remove(&name);
                        b.sink.service_lost(name);
                    }
                }
            }
            if got.error != 0 {
                b.request = None;
                b.retry_at = retry_at;
                b.sweep_at = None;
                for i in b.instances.values_mut() {
                    i.stale = true;
                    i.seen.clear();
                    i.resolve = None;
                    i.follow = None;
                    i.lookup = None;
                    i.look_at = None;
                }
            }
        }
    }
}

impl Instance {
    /// Whether something new is known of it.
    fn read(&mut self, ready: &HashSet<c_int>, interface: u32) -> bool {
        let mut new = false;
        if let Some(r) = self.resolve.as_mut().filter(|r| ready.contains(&r.fd())) {
            let got = r.read();
            if let Some(now) = got.resolved {
                if now.host != self.host || self.lookup.is_none() {
                    self.lookup = lookup(&now.host, interface);
                    self.addresses.clear();
                }
                if self.follow.is_none() {
                    self.follow = follow(&now.fullname, interface);
                }
                if self.follow.is_none() {
                    self.look_at = Some(Instant::now() + LOOK_AGAIN);
                }
                (self.host, self.port, self.txt) = (now.host, now.port, now.txt);
                self.resolve = None;
                new = true;
            } else if got.error != 0 {
                self.resolve = None;
                self.look_at = Some(Instant::now() + LOOK_AGAIN);
            }
        }
        if let Some(r) = self.follow.as_mut().filter(|r| ready.contains(&r.fd())) {
            let got = r.read();
            if let Some(txt) = got.txt
                && txt != self.txt
            {
                self.txt = txt;
                new = true;
            }
            if got.error != 0 {
                self.follow = None;
                self.look_at = Some(Instant::now() + LOOK_AGAIN);
            }
        }
        if let Some(r) = self.lookup.as_mut().filter(|r| ready.contains(&r.fd())) {
            let got = r.read();
            for (came, ip) in got.addresses {
                let known = self.addresses.contains(&ip);
                if came && !known {
                    self.addresses.push(ip);
                    new = true;
                } else if !came && known {
                    self.addresses.retain(|a| *a != ip);
                    new = true;
                }
            }
            if got.error != 0 {
                self.lookup = None;
            }
        }
        new
    }

    fn service(&self, name: &str) -> PlatformService {
        PlatformService {
            instance: name.to_owned(),
            host: self.host.clone(),
            port: self.port,
            addresses: self.addresses.clone(),
            txt: read_txt(&self.txt),
        }
    }
}

/// Asks for the host, the port and the TXT record of an instance.
fn resolve(kind: &CStr, name: &str, interface: u32) -> Option<Request> {
    let name = c_string(name).ok()?;
    // SAFETY: as in `Worker::start_dead`.
    Request::open(|r, context| unsafe {
        DNSServiceResolve(
            r,
            0,
            interface,
            name.as_ptr(),
            kind.as_ptr(),
            c"local.".as_ptr(),
            on_resolve,
            context,
        )
    })
    .ok()
}

/// Follows the TXT record: devices say with it that they ask to be let in,
/// so it changes while the instance stays.
fn follow(fullname: &str, interface: u32) -> Option<Request> {
    let name = c_string(fullname).ok()?;
    // SAFETY: as in `Worker::start_dead`.
    Request::open(|r, context| unsafe {
        DNSServiceQueryRecord(
            r,
            0,
            interface,
            name.as_ptr(),
            TYPE_TXT,
            CLASS_IN,
            on_txt,
            context,
        )
    })
    .ok()
}

fn lookup(host: &str, interface: u32) -> Option<Request> {
    let host = c_string(host).ok()?;
    // The names of this machine are not on the interface of the tests.
    let interface = if interface == LOCAL_ONLY {
        0
    } else {
        interface
    };
    // SAFETY: as in `Worker::start_dead`.
    Request::open(|r, context| unsafe {
        DNSServiceGetAddrInfo(
            r,
            0,
            interface,
            PROTOCOL_IPV4_IPV6,
            host.as_ptr(),
            on_address,
            context,
        )
    })
    .ok()
}

/// Checked by [`write_txt`].
fn len(txt: &[u8]) -> u16 {
    u16::try_from(txt.len()).unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn txt_there_and_back() {
        let record = write_txt(&[("id".into(), "a=b".into()), ("v".into(), String::new())]);
        assert_eq!(
            read_txt(&record.unwrap()),
            [
                ("id".into(), Some(b"a=b".to_vec())),
                ("v".into(), Some(Vec::new())),
            ]
        );
        // A flag, an empty entry and a length past the end.
        assert_eq!(
            read_txt(b"\x04flag\x00\x09k=v"),
            [("flag".into(), None), ("k".into(), Some(b"v".to_vec()))]
        );
        assert!(write_txt(&[("k".into(), "x".repeat(300))]).is_err());
    }
}
