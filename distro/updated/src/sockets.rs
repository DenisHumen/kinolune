// SPDX-License-Identifier: MPL-2.0

//! The sockets of the agent: from systemd, or its own.

use std::env;
use std::fs;
use std::io;
use std::os::fd::{FromRawFd, OwnedFd, RawFd};
use std::os::unix::fs::{PermissionsExt, chown};
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};

/// The API of the web control and, on Kinolune OS, the session socket for the
/// screen of the device (DIST-036).
#[derive(Debug)]
pub struct Sockets {
    pub api: Socket,
    pub session: Option<Socket>,
    /// They came from systemd.
    pub activated: bool,
}

#[derive(Debug)]
pub struct Socket {
    listener: UnixListener,
    /// The file of a socket of our own goes away with it.
    file: Option<PathBuf>,
}

impl Drop for Socket {
    fn drop(&mut self) {
        if let Some(file) = &self.file {
            let _ = fs::remove_file(file);
        }
    }
}

impl Socket {
    fn inherited(listener: UnixListener) -> Socket {
        Socket {
            listener,
            file: None,
        }
    }

    /// Creates a socket that only root and `group` may use.
    fn create(path: &Path, group: &str) -> io::Result<Socket> {
        if let Some(dir) = path.parent().filter(|d| !d.as_os_str().is_empty()) {
            fs::create_dir_all(dir)?;
        }
        let _ = fs::remove_file(path); // left over by a run that crashed
        let listener = UnixListener::bind(path)?;
        let socket = Socket {
            listener,
            file: Some(path.to_owned()),
        };
        fs::set_permissions(path, fs::Permissions::from_mode(0o660))?;
        if let Some(gid) = group_id(group) {
            let _ = chown(path, None, Some(gid));
        }
        Ok(socket)
    }

    /// The socket for the runtime to accept connections from.
    pub fn accept(&self) -> io::Result<tokio::net::UnixListener> {
        let listener = self.listener.try_clone()?;
        listener.set_nonblocking(true)?;
        tokio::net::UnixListener::from_std(listener)
    }

    pub fn path(&self) -> String {
        let address = self.listener.local_addr().ok();
        address
            .and_then(|a| Some(a.as_pathname()?.display().to_string()))
            .unwrap_or_default()
    }
}

/// The number of a group in /etc/group.
fn group_id(name: &str) -> Option<u32> {
    let groups = fs::read_to_string("/etc/group").ok()?;
    groups.lines().find_map(|line| {
        let mut fields = line.split(':');
        (!name.is_empty() && fields.next()? == name).then(|| fields.nth(1)?.parse().ok())?
    })
}

/// Creates the sockets; no session socket when its path is empty.
pub fn create(
    api: &str,
    api_group: &str,
    session: &str,
    session_group: &str,
) -> io::Result<Sockets> {
    let at = |path: &str, group| {
        Socket::create(Path::new(path), group)
            .map_err(|e| io::Error::new(e.kind(), format!("listen {path}: {e}")))
    };
    Ok(Sockets {
        api: at(api, api_group)?,
        session: if session.is_empty() {
            None
        } else {
            Some(at(session, session_group)?)
        },
        activated: false,
    })
}

/// The sockets systemd passed to this process, by FileDescriptorName: "api"
/// and "session"; one without a name is the API. `None` when there are none.
pub fn from_systemd() -> io::Result<Option<Sockets>> {
    let number = |name| env::var(name).ok().and_then(|v| v.parse::<u32>().ok());
    if number("LISTEN_PID") != Some(std::process::id()) {
        return Ok(None);
    }
    let count = number("LISTEN_FDS").unwrap_or_default();
    if count == 0 {
        return Ok(None);
    }
    let names = env::var("LISTEN_FDNAMES").unwrap_or_default();
    let mut names = names.split(':');
    let (mut api, mut session) = (None, None);
    for fd in (3..).take(count as usize) {
        let listener =
            take(fd).map_err(|e| io::Error::new(e.kind(), format!("socket activation: {e}")))?;
        match names.next().unwrap_or_default() {
            "session" => session = Some(Socket::inherited(listener)),
            _ if api.is_none() => api = Some(Socket::inherited(listener)),
            _ => {}
        }
    }
    let api = api.ok_or_else(|| io::Error::other("socket activation: no API socket"))?;
    Ok(Some(Sockets {
        api,
        session,
        activated: true,
    }))
}

/// Takes a listening socket that systemd opened for this process.
fn take(fd: RawFd) -> io::Result<UnixListener> {
    // SAFETY: LISTEN_PID named this process, so the descriptors from 3 on are
    // ours by the protocol of sd_listen_fds(3). `from_systemd` runs once,
    // before anything else of the program opens one, and takes each number once.
    #[allow(unsafe_code)]
    let passed = unsafe { OwnedFd::from_raw_fd(fd) };
    // The copy is closed in the programs the agent starts; the passed one,
    // which is not, is closed here.
    let listener = UnixListener::from(passed.try_clone()?);
    if listener.local_addr().is_err() {
        return Err(io::Error::other("not a unix socket"));
    }
    Ok(listener)
}

#[cfg(test)]
mod tests {
    use std::os::unix::fs::FileTypeExt;

    use super::*;

    fn private(path: &Path) -> bool {
        let m = fs::metadata(path).unwrap();
        m.file_type().is_socket() && m.permissions().mode() & 0o777 == 0o660
    }

    #[test]
    fn a_socket_is_private_and_replaces_a_stale_one() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("run/api.sock");
        let mut crashed = Socket::create(&path, "").unwrap();
        assert!(private(&path));
        crashed.file = None; // the file stays behind
        drop(crashed);
        assert!(path.exists());
        drop(Socket::create(&path, "no-such-group").unwrap());
        assert!(!path.exists(), "the file stays after a clean end");
    }

    /// DIST-036: no session socket unless asked for.
    #[test]
    fn the_session_socket() {
        let dir = tempfile::tempdir().unwrap();
        let at = |name: &str| dir.path().join(name).display().to_string();
        let s = create(&at("api.sock"), "", &at("session.sock"), "").unwrap();
        assert!(!s.activated && private(&dir.path().join("session.sock")));
        assert_eq!(s.api.path(), at("api.sock"));
        drop(s);
        assert!(
            create(&at("api.sock"), "", "", "")
                .unwrap()
                .session
                .is_none()
        );
    }

    #[test]
    fn groups() {
        assert_eq!(group_id("root"), Some(0));
        assert_eq!(group_id(""), None);
        assert_eq!(group_id("no-such-group"), None);
    }
}
