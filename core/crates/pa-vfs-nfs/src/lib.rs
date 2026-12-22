// SPDX-License-Identifier: MPL-2.0
//! NFS backend of [`pa_vfs`] (NET-005).
//!
//! Plays media from NFS exports: a NAS (Synology, QNAP, TrueNAS, Unraid) or
//! a Linux server. [`NfsFs`] implements [`pa_vfs::Vfs`] with a small client
//! of its own (ONC RPC over TCP, NFSv3 with MOUNT and the port mapper,
//! NFSv4.0), so nothing is mounted, no administrator rights are needed and
//! there is no C library to build. It passes the shared contract suite
//! against NFS-Ganesha in Docker (`tests/servers/`) over v3 and v4.
//!
//! ```no_run
//! use pa_vfs::{ByteSource, Vfs, VfsPath};
//! use pa_vfs_nfs::{NfsConfig, NfsFs};
//!
//! let fs = NfsFs::new(NfsConfig::new("nas.local").with_root("/volume1/video"))?;
//! for entry in fs.list(&VfsPath::parse("/Movies")?)? {
//!     println!("{} {:?}", entry.name, entry.metadata.kind);
//! }
//! let movie = fs.open(&VfsPath::parse("/Movies/Dune (2021).mkv")?)?;
//! let mut header = [0u8; 4];
//! movie.read_exact_at(0, &mut header)?;
//! # Ok::<(), pa_vfs::VfsError>(())
//! ```
//!
//! **Read-only and stateless:** files are read with NFSv3 `READ`, or NFSv4
//! `READ` with the special state id that needs no `OPEN`. There is no lease to
//! renew and nothing to clean up on the server, so a paused film continues
//! after any break, also after a server restart.
//!
//! **Access:** NFS has no password. The server decides by the address of
//! this device and trusts the user and group numbers the client sends
//! ([`NfsConfig::uid`], `AUTH_SYS`). Kerberos exports are refused with a
//! clear error. Most servers want the client on a reserved port (below
//! 1024): it is used where the system allows it (Windows, macOS, iOS, root);
//! elsewhere the export needs the `insecure` option.
//!
//! **Reading:** sequential reads keep a window of requests in flight on a
//! connection of their own ([`NfsConfig::read_ahead`]); the first bytes
//! return as soon as the first reply is here. Design notes: ADR-0260.

mod config;
mod conn;
mod error;
mod fs;
mod proto;
mod rpc;
mod source;
mod xdr;

#[cfg(test)]
mod fake;

pub use config::{DEFAULT_READ_AHEAD, NOBODY, NfsConfig, Version};
pub use fs::NfsFs;
