// SPDX-License-Identifier: MPL-2.0
//! Server status codes and their mapping to [`VfsError`].

use std::fmt;

use pa_vfs::{ErrorKind, VfsError};

/// Why a request failed.
#[derive(Debug)]
pub(crate) enum Fail {
    /// The server answered with this NFS status; the connection is fine.
    /// NFSv3 and NFSv4 use the same numbers for the same meaning.
    Status(u32),
    /// The server does not have this protocol version or service.
    NoVersion,
    /// Anything else: network, malformed replies. The connection is not
    /// used again.
    Vfs(VfsError),
}

impl From<VfsError> for Fail {
    fn from(e: VfsError) -> Self {
        Self::Vfs(e)
    }
}

pub(crate) const PERM: u32 = 1;
pub(crate) const NOENT: u32 = 2;
pub(crate) const ACCES: u32 = 13;
pub(crate) const NOTDIR: u32 = 20;
pub(crate) const INVAL: u32 = 22;
/// `ELOOP`; made here, no server sends it.
pub(crate) const LOOP: u32 = 40;
pub(crate) const STALE: u32 = 70;
pub(crate) const BADHANDLE: u32 = 10001;
pub(crate) const BAD_COOKIE: u32 = 10003;
pub(crate) const NOTSUPP: u32 = 10004;
pub(crate) const DELAY: u32 = 10008;
pub(crate) const GRACE: u32 = 10013;
pub(crate) const FHEXPIRED: u32 = 10014;
pub(crate) const WRONGSEC: u32 = 10016;
pub(crate) const MINOR_VERS_MISMATCH: u32 = 10021;

/// A malformed reply.
pub(crate) fn bad_reply() -> Fail {
    Fail::Vfs(VfsError::new(
        ErrorKind::Other,
        "the NFS server sent a malformed reply",
    ))
}

impl Fail {
    /// The file handle is not valid any more: look the path up again.
    pub(crate) fn is_stale(&self) -> bool {
        matches!(self, Self::Status(STALE | BADHANDLE | FHEXPIRED))
    }

    /// The path leads nowhere (a dangling link).
    pub(crate) fn is_missing(&self) -> bool {
        matches!(self, Self::Status(NOENT | NOTDIR | LOOP | INVAL))
    }

    pub(crate) fn into_vfs(self, context: impl fmt::Display) -> VfsError {
        let status = match self {
            Self::Vfs(e) => return e,
            Self::NoVersion => {
                return VfsError::new(
                    ErrorKind::Unsupported,
                    format!("{context}: the server does not offer this NFS version"),
                );
            }
            Self::Status(s) => s,
        };
        let (kind, text) = match status {
            PERM | ACCES => (ErrorKind::PermissionDenied, "permission denied"),
            NOENT => (ErrorKind::NotFound, "no such file or folder"),
            5 => (ErrorKind::Other, "I/O error on the server"),
            NOTDIR => (ErrorKind::NotADirectory, "not a directory"),
            21 => (ErrorKind::IsADirectory, "is a directory"),
            INVAL | 63 => (ErrorKind::InvalidPath, "the server refuses this name"),
            LOOP => (ErrorKind::Other, "too many symbolic links"),
            STALE | BADHANDLE | FHEXPIRED => (ErrorKind::Unavailable, "the file is gone"),
            NOTSUPP => (ErrorKind::Unsupported, "not supported by the server"),
            DELAY | GRACE => (ErrorKind::Unavailable, "the server is busy"),
            WRONGSEC => (
                ErrorKind::PermissionDenied,
                "the export needs Kerberos, which is not supported",
            ),
            MINOR_VERS_MISMATCH => (ErrorKind::Unsupported, "no NFSv4.0 on the server"),
            _ => (ErrorKind::Other, "NFS error"),
        };
        VfsError::new(kind, format!("{context}: {text} (NFS status {status})"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn statuses_map_to_kinds() {
        for (status, kind) in [
            (NOENT, ErrorKind::NotFound),
            (ACCES, ErrorKind::PermissionDenied),
            (PERM, ErrorKind::PermissionDenied),
            (NOTDIR, ErrorKind::NotADirectory),
            (21, ErrorKind::IsADirectory),
            (STALE, ErrorKind::Unavailable),
            (DELAY, ErrorKind::Unavailable),
            (WRONGSEC, ErrorKind::PermissionDenied),
            (12345, ErrorKind::Other),
        ] {
            let e = Fail::Status(status).into_vfs("/x");
            assert_eq!(e.kind(), kind, "{status}");
            assert!(e.message().contains("/x"), "{e}");
        }
    }
}
