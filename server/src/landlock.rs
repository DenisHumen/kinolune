// SPDX-License-Identifier: MPL-2.0
//! The server takes the right to change files away from itself (SRV-028).
//!
//! A folder mounted read-only is not enough: a disk plugged in later appears
//! inside it as a mount of its own and may be written to (seen with Docker
//! 24 and 29 and with `ProtectSystem=strict`). Landlock, a kernel feature
//! that needs no rights, closes that: after [`only_write_to`] this process
//! and every program it starts (FFmpeg) create, change and delete files in
//! the named folders only, whatever is mounted elsewhere, and there is no
//! way back. Reading stays as it is. It covers what is in a file, names and
//! deletion; the times of a file and its `user.*` attributes it does not.
//!
//! The installer turns it on (`ALPHA_MEDIA_READ_ONLY`), after it asked the
//! program with [`works`]. A kernel older than 6.2 has a Landlock that does
//! not stop a file from being cut to nothing: it is used for the rest, and
//! still counts as none.

use std::path::Path;

/// It was asked for and did not work: the server could change files on a disk
/// that is plugged in later. Shown to the administrator.
static REFUSED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Remembers that [`only_write_to`] was asked for and failed.
pub fn refused() {
    REFUSED.store(true, std::sync::atomic::Ordering::Relaxed);
}

/// Whether [`refused`] was called.
pub fn is_refused() -> bool {
    REFUSED.load(std::sync::atomic::Ordering::Relaxed)
}

/// Landlock version that also guards against truncation (Linux 6.2).
#[cfg(target_os = "linux")]
const ENOUGH: libc::c_long = 3;

#[cfg(target_os = "linux")]
mod sys {
    use std::ffi::CString;
    use std::io::{Error, Result};
    use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
    use std::os::unix::ffi::OsStrExt;
    use std::path::Path;

    // The same numbers on every architecture; not in every libc yet.
    const CREATE_RULESET: libc::c_long = 444;
    const ADD_RULE: libc::c_long = 445;
    const RESTRICT_SELF: libc::c_long = 446;
    const CREATE_RULESET_VERSION: libc::c_uint = 1;
    const RULE_PATH_BENEATH: libc::c_int = 1;

    /// `LANDLOCK_ACCESS_FS_*`: write, remove, make (every kind), link or
    /// move between folders, truncate.
    const CHANGE: u64 = (1 << 1) | (0x7ff << 4);
    /// Of these, what came with version 2 (moving between folders, never
    /// possible before) and with version 3.
    const REFER: u64 = 1 << 13;
    const TRUNCATE: u64 = 1 << 14;

    #[repr(C)]
    struct RulesetAttr {
        handled_access_fs: u64,
    }

    #[repr(C, packed)]
    struct PathBeneathAttr {
        allowed_access: u64,
        parent_fd: i32,
    }

    fn check(r: libc::c_long) -> Result<libc::c_long> {
        if r < 0 {
            Err(Error::last_os_error())
        } else {
            Ok(r)
        }
    }

    /// The Landlock version of the kernel; an error without Landlock.
    pub fn version() -> Result<libc::c_long> {
        // SAFETY: with this flag the call only returns a number.
        check(unsafe {
            libc::syscall(
                CREATE_RULESET,
                std::ptr::null::<RulesetAttr>(),
                0usize,
                CREATE_RULESET_VERSION,
            )
        })
    }

    pub fn restrict(dirs: &[&Path], version: libc::c_long) -> Result<()> {
        let change = match version {
            1 => CHANGE & !(REFER | TRUNCATE),
            2 => CHANGE & !TRUNCATE,
            _ => CHANGE,
        };
        let attr = RulesetAttr {
            handled_access_fs: change,
        };
        // SAFETY: `attr` lives through the call; the result is a new
        // descriptor of ours.
        let ruleset = unsafe {
            let fd = check(libc::syscall(
                CREATE_RULESET,
                &raw const attr,
                size_of::<RulesetAttr>(),
                0 as libc::c_uint,
            ))?;
            OwnedFd::from_raw_fd(fd as i32)
        };
        for dir in dirs {
            let Ok(path) = CString::new(dir.as_os_str().as_bytes()) else {
                continue;
            };
            // SAFETY: `path` is a C string; the result is checked.
            let fd = unsafe {
                libc::open(
                    path.as_ptr(),
                    libc::O_PATH | libc::O_CLOEXEC | libc::O_DIRECTORY,
                )
            };
            if fd < 0 {
                // Not there: nothing to write to.
                continue;
            }
            // SAFETY: a descriptor opened just now.
            let folder = unsafe { OwnedFd::from_raw_fd(fd) };
            let rule = PathBeneathAttr {
                allowed_access: change,
                parent_fd: folder.as_raw_fd(),
            };
            // SAFETY: `rule` and both descriptors live through the call.
            check(unsafe {
                libc::syscall(
                    ADD_RULE,
                    ruleset.as_raw_fd(),
                    RULE_PATH_BENEATH,
                    &raw const rule,
                    0 as libc::c_uint,
                )
            })?;
        }
        // SAFETY: plain calls; both only take rights away.
        unsafe {
            check(libc::c_long::from(libc::prctl(
                libc::PR_SET_NO_NEW_PRIVS,
                1 as libc::c_ulong,
                0 as libc::c_ulong,
                0 as libc::c_ulong,
                0 as libc::c_ulong,
            )))?;
            check(libc::syscall(
                RESTRICT_SELF,
                ruleset.as_raw_fd(),
                0 as libc::c_uint,
            ))?;
        }
        Ok(())
    }
}

/// From now on this thread, and every thread and program it starts, changes
/// files in `dirs` only. Call it before other threads start: they would keep
/// their rights. `Err` says what is missing here: everything, or only the
/// guard against cutting a file (the rest is taken away all the same).
pub fn only_write_to(dirs: &[&Path]) -> Result<(), String> {
    #[cfg(target_os = "linux")]
    {
        match sys::version() {
            Ok(v) => {
                sys::restrict(dirs, v).map_err(|e| format!("Landlock: {e}"))?;
                if v >= ENOUGH {
                    return Ok(());
                }
                Err(format!(
                    "Landlock {v} of this kernel does not stop a file from being cut to nothing"
                ))
            }
            Err(e) => Err(format!("no Landlock here: {e}")),
        }
    }
    #[cfg(not(target_os = "linux"))]
    {
        let _ = dirs;
        Err("Landlock is a feature of Linux".to_owned())
    }
}

/// Whether [`only_write_to`] works here. It is really done, so this is for a
/// process that ends right after (`alpha-media can-lock`).
pub fn works() -> Result<(), String> {
    only_write_to(&[])
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::*;

    #[test]
    fn nothing_changes_outside_the_named_folders() {
        // On a thread of its own: the restriction lasts as long as it.
        std::thread::spawn(|| {
            let tmp = tempfile::tempdir().unwrap();
            let (data, films) = (tmp.path().join("data"), tmp.path().join("films"));
            std::fs::create_dir_all(&data).unwrap();
            std::fs::create_dir_all(&films).unwrap();
            let film = films.join("a.mkv");
            std::fs::write(&film, b"film").unwrap();
            if let Err(e) = only_write_to(&[&data, Path::new("/dev"), Path::new("/nowhere")]) {
                eprintln!("SKIPPED: {e}");
                return;
            }
            std::fs::write(data.join("a"), b"1").unwrap();
            std::fs::rename(data.join("a"), data.join("b")).unwrap();
            std::fs::remove_file(data.join("b")).unwrap();
            assert_eq!(std::fs::read(&film).unwrap(), b"film");
            assert_eq!(std::fs::read_dir(&films).unwrap().count(), 1);
            let denied = |r: std::io::Result<()>| {
                assert_eq!(r.unwrap_err().kind(), std::io::ErrorKind::PermissionDenied);
            };
            denied(std::fs::write(&film, b""));
            denied(std::fs::write(films.join("new"), b""));
            denied(std::fs::remove_file(&film));
            denied(std::fs::rename(&film, films.join("b.mkv")));
            denied(std::fs::create_dir(films.join("d")));
            let c = std::ffi::CString::new(film.to_str().unwrap()).unwrap();
            // SAFETY: a C string and a number.
            assert_eq!(unsafe { libc::truncate(c.as_ptr(), 0) }, -1, "truncated");
            // A program started from here is held as well.
            let sh = std::process::Command::new("sh")
                .args(["-c", "echo x > \"$0\"", film.to_str().unwrap()])
                .stderr(std::process::Stdio::null())
                .status()
                .unwrap();
            assert!(!sh.success());
            assert_eq!(std::fs::read(&film).unwrap(), b"film");
        })
        .join()
        .unwrap();
    }
}
