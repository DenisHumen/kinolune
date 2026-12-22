// SPDX-License-Identifier: MPL-2.0
//! Source configuration.

use std::time::Duration;

/// Which protocol version to speak.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Version {
    /// NFSv4.0, and NFSv3 where the server has no v4 or the folder is not
    /// there over v4 (default).
    #[default]
    Auto,
    /// NFSv3 only (with the MOUNT protocol).
    V3,
    /// NFSv4.0 only.
    V4,
}

/// The conventional "nobody" user and group number.
pub const NOBODY: u32 = 65534;

/// Default read-ahead window: at 100 Mbit/s a third of a second, and enough
/// in flight to fill a gigabit link with 30 ms of delay.
pub const DEFAULT_READ_AHEAD: usize = 4 * 1024 * 1024;

/// How to reach one NFS source.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NfsConfig {
    /// Host name or IP address (IPv6 without brackets).
    pub host: String,
    /// TCP port of the NFS service.
    pub port: u16,
    /// Port of the port mapper, asked for the MOUNT service (v3 only).
    pub portmap_port: u16,
    /// Port of the MOUNT service, when it is known; the port mapper is not
    /// asked then (v3 only).
    pub mount_port: Option<u16>,
    /// Protocol version.
    pub version: Version,
    /// Folder on the server that is the source root: an export
    /// (`/volume1/video`) or a folder inside one. Empty: the server root,
    /// which over v4 lists the exports.
    pub root: String,
    /// User number sent with every request.
    pub uid: u32,
    /// Group number sent with every request.
    pub gid: u32,
    /// Connect and read timeout.
    pub timeout: Duration,
    /// Largest window of a sequential read in flight; `0` disables reading
    /// ahead.
    pub read_ahead: usize,
    /// Idle connections kept for listings and random reads.
    pub max_idle: usize,
}

impl NfsConfig {
    /// A source at `host:2049`, any version, as [`NOBODY`].
    pub fn new(host: impl Into<String>) -> Self {
        Self {
            host: host.into(),
            port: 2049,
            portmap_port: 111,
            mount_port: None,
            version: Version::Auto,
            root: String::new(),
            uid: NOBODY,
            gid: NOBODY,
            timeout: Duration::from_secs(20),
            read_ahead: DEFAULT_READ_AHEAD,
            max_idle: 4,
        }
    }

    /// Sets the NFS port.
    #[must_use]
    pub fn with_port(mut self, port: u16) -> Self {
        self.port = port;
        self
    }

    /// Sets the port mapper's port.
    #[must_use]
    pub fn with_portmap_port(mut self, port: u16) -> Self {
        self.portmap_port = port;
        self
    }

    /// Sets the MOUNT port.
    #[must_use]
    pub fn with_mount_port(mut self, port: u16) -> Self {
        self.mount_port = Some(port);
        self
    }

    /// Sets the protocol version.
    #[must_use]
    pub fn with_version(mut self, version: Version) -> Self {
        self.version = version;
        self
    }

    /// Sets the root folder.
    #[must_use]
    pub fn with_root(mut self, root: impl Into<String>) -> Self {
        self.root = root.into();
        self
    }

    /// Sets the user and group numbers.
    #[must_use]
    pub fn with_user(mut self, uid: u32, gid: u32) -> Self {
        self.uid = uid;
        self.gid = gid;
        self
    }

    /// Sets the timeout.
    #[must_use]
    pub fn with_timeout(mut self, timeout: Duration) -> Self {
        self.timeout = timeout;
        self
    }

    /// Sets the read-ahead window.
    #[must_use]
    pub fn with_read_ahead(mut self, bytes: usize) -> Self {
        self.read_ahead = bytes;
        self
    }
}
