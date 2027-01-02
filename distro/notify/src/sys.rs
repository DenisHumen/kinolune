// SPDX-License-Identifier: MPL-2.0

//! The few questions to the system that the standard library does not ask.
//! All `unsafe` code of the program is here.

use std::{
    ffi::CString,
    io,
    mem::MaybeUninit,
    os::unix::{ffi::OsStrExt, fs::MetadataExt},
    path::Path,
    sync::atomic::{AtomicBool, Ordering},
    time::Duration,
};

/// Seconds east of UTC at the moment `secs`, by the time zone of the server.
pub fn utc_offset(secs: i64) -> i32 {
    let mut tm = MaybeUninit::<libc::tm>::uninit();
    // SAFETY: both pointers are valid for the call, and `tm` is read only
    // when localtime_r says that it has filled it.
    unsafe {
        if libc::localtime_r(&secs, tm.as_mut_ptr()).is_null() {
            return 0;
        }
        tm.assume_init().tm_gmtoff as i32
    }
}

/// Time since the computer was started, without the time it slept.
pub fn uptime() -> Duration {
    let mut ts = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    // SAFETY: the pointer is valid for the call; this clock is always there,
    // and a failure leaves the zeros.
    unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut ts) };
    Duration::new(ts.tv_sec as u64, ts.tv_nsec as u32)
}

/// Room of the filesystem at a path, in bytes.
pub struct Room {
    pub total: u64,
    /// Free for everybody but root.
    pub free: u64,
}

pub fn room(path: &Path) -> io::Result<Room> {
    let path = CString::new(path.as_os_str().as_bytes())?;
    let mut fs = MaybeUninit::<libc::statvfs>::uninit();
    // SAFETY: `path` ends with a zero byte, `fs` is big enough, and it is
    // read only after the call has succeeded.
    let fs = unsafe {
        if libc::statvfs(path.as_ptr(), fs.as_mut_ptr()) != 0 {
            return Err(io::Error::last_os_error());
        }
        fs.assume_init()
    };
    Ok(Room {
        total: fs.f_blocks * fs.f_frsize,
        free: fs.f_bavail * fs.f_frsize,
    })
}

/// `dir` is the top of a mounted filesystem.
pub fn is_mount(dir: &Path) -> bool {
    let dev = |p: &Path| std::fs::metadata(p).map(|m| m.dev()).ok();
    match (dev(dir), dir.parent().and_then(dev)) {
        (Some(here), Some(up)) => here != up,
        _ => false,
    }
}

static TERMINATED: AtomicBool = AtomicBool::new(false);

extern "C" fn on_signal(_: libc::c_int) {
    TERMINATED.store(true, Ordering::Relaxed);
}

/// From now on SIGTERM and SIGINT do not kill: [`terminated`] tells.
pub fn watch_signals() {
    let f = on_signal as extern "C" fn(libc::c_int);
    for s in [libc::SIGTERM, libc::SIGINT] {
        // SAFETY: the handler only stores to an atomic, which is allowed in
        // a signal handler.
        unsafe { libc::signal(s, f as libc::sighandler_t) };
    }
}

pub fn terminated() -> bool {
    TERMINATED.load(Ordering::Relaxed)
}
