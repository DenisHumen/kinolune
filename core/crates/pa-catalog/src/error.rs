// SPDX-License-Identifier: MPL-2.0
//! Error type of the catalog.

use pa_library::rusqlite;

/// Why a catalog operation failed.
#[derive(Debug, thiserror::Error)]
#[non_exhaustive]
pub enum Error {
    /// Opening, migrating or querying the library database.
    #[error("library: {0}")]
    Library(#[from] pa_library::Error),
    /// The scan of a source failed as a whole.
    #[error("scan: {0}")]
    Scan(#[from] pa_scanner::ScanError),
    /// A file could not be read.
    #[error("io: {0}")]
    Io(String),
    /// No such source, item or file.
    #[error("not found: {0}")]
    NotFound(String),
    /// An argument is not acceptable.
    #[error("invalid: {0}")]
    Invalid(String),
    /// The active profile may not do this (a wrong PIN, LIB-012).
    #[error("denied: {0}")]
    Denied(String),
    /// The source keeps its files: it is read-only, or its owner switched
    /// deleting off (SRV-030).
    #[error("{0}")]
    ReadOnly(String),
    /// The source is too old for this; it has to be updated (SRV-030).
    #[error("{0}")]
    Outdated(String),
    /// A media file is open somewhere and cannot be changed now (BUG-204).
    #[error("{0}")]
    FileInUse(String),
    /// Sync: recording or applying an op (UI-019).
    #[error("sync: {0}")]
    Sync(String),
    /// A provider request failed or no provider is set up (META-016
    /// manual search).
    #[error("provider: {0}")]
    Provider(String),
}

impl Error {
    /// Stable code for the app (CORE-009, ADR-0121): the words of
    /// `pa_runtime::error_codes` plus `foreign_database` (the file is not a
    /// library of this app, e.g. a v0 database to import),
    /// `database_version` (written by a newer or diverged build) and
    /// `database_corrupt` (a damaged page, BUG-076: the catalog repairs it,
    /// see [`Catalog::check_integrity`](crate::Catalog::check_integrity)).
    #[must_use]
    pub fn code(&self) -> &'static str {
        use pa_scanner::ScanError;
        if self.is_corrupt() {
            return "database_corrupt";
        }
        if let Some(code) = self.passing_code() {
            return code;
        }
        match self {
            Self::Library(e) => match e {
                pa_library::Error::Invalid(_) => "invalid",
                pa_library::Error::Sync(_) => "sync",
                pa_library::Error::ForeignDatabase { .. } => "foreign_database",
                pa_library::Error::ChecksumMismatch { .. }
                | pa_library::Error::UnknownMigration { .. }
                | pa_library::Error::OutOfOrder { .. } => "database_version",
                _ => "database",
            },
            Self::Scan(ScanError::SourceNotFound(_)) => "not_found",
            Self::Scan(ScanError::SourceUnavailable(_)) => "unreachable",
            Self::Scan(_) => "database",
            Self::Io(_) => "io",
            Self::NotFound(_) => "not_found",
            Self::Invalid(_) => "invalid",
            Self::Denied(_) => "denied",
            Self::ReadOnly(_) => "read_only",
            Self::Outdated(_) => "outdated",
            Self::FileInUse(_) => "file_in_use",
            Self::Sync(_) => "sync",
            Self::Provider(_) => "provider",
        }
    }
}

impl Error {
    /// BUG-399: the database is fine, but there is no room to work with it
    /// (`no_space`) or another program holds it (`busy`).
    fn passing_code(&self) -> Option<&'static str> {
        use rusqlite::ErrorCode::{DatabaseBusy, DatabaseLocked, DiskFull};
        let Self::Library(pa_library::Error::Sqlite(rusqlite::Error::SqliteFailure(f, _))) = self
        else {
            return None;
        };
        match f.code {
            DiskFull => Some("no_space"),
            // The `-shm` file next to the database could not grow to its
            // 32 KB: how a full disk shows itself on open.
            _ if f.extended_code == rusqlite::ffi::SQLITE_IOERR_SHMSIZE => Some("no_space"),
            DatabaseBusy | DatabaseLocked => Some("busy"),
            _ => None,
        }
    }

    /// SQLite found a damaged page (`SQLITE_CORRUPT`, "database disk image
    /// is malformed") or a file that is not a database (`SQLITE_NOTADB`):
    /// retrying does not help, the file needs a repair (BUG-076).
    #[must_use]
    pub fn is_corrupt(&self) -> bool {
        use pa_scanner::ScanError;
        fn sqlite(e: &rusqlite::Error) -> bool {
            matches!(
                e.sqlite_error_code(),
                Some(rusqlite::ErrorCode::DatabaseCorrupt | rusqlite::ErrorCode::NotADatabase)
            )
        }
        match self {
            Self::Library(pa_library::Error::Sqlite(e))
            | Self::Scan(
                ScanError::Library(e) | ScanError::Catalog(pa_library::Error::Sqlite(e)),
            ) => sqlite(e),
            _ => false,
        }
    }
}

impl From<pa_sync::Error> for Error {
    fn from(e: pa_sync::Error) -> Self {
        Self::Sync(e.to_string())
    }
}

impl From<rusqlite::Error> for Error {
    fn from(e: rusqlite::Error) -> Self {
        Self::Library(pa_library::Error::Sqlite(e))
    }
}

impl From<pa_vfs::VfsError> for Error {
    fn from(e: pa_vfs::VfsError) -> Self {
        if e.kind() == pa_vfs::ErrorKind::InUse {
            return Self::FileInUse(e.to_string());
        }
        Self::Io(e.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_error_has_a_snake_case_code() {
        let errors = [
            Error::Library(pa_library::Error::Invalid("x")),
            Error::Library(pa_library::Error::ForeignDatabase { legacy_v0: true }),
            Error::Library(pa_library::Error::OutOfOrder { version: 1 }),
            Error::Library(pa_library::Error::Sqlite(rusqlite::Error::InvalidQuery)),
            Error::Scan(pa_scanner::ScanError::SourceNotFound(1)),
            Error::Io("x".into()),
            Error::NotFound("x".into()),
            Error::Invalid("x".into()),
            Error::Denied("x".into()),
            Error::ReadOnly("x".into()),
            Error::Outdated("x".into()),
            Error::FileInUse("x".into()),
            Error::Sync("x".into()),
            Error::Provider("x".into()),
        ];
        for e in errors {
            let code = e.code();
            assert!(
                !code.is_empty() && code.bytes().all(|b| b.is_ascii_lowercase() || b == b'_'),
                "{e}: {code}"
            );
        }
        // BUG-399: the app says what to do about it, not «report a bug».
        for (sqlite, code) in [
            (rusqlite::ffi::SQLITE_FULL, "no_space"),
            (rusqlite::ffi::SQLITE_IOERR_SHMSIZE, "no_space"),
            (rusqlite::ffi::SQLITE_BUSY, "busy"),
            (rusqlite::ffi::SQLITE_LOCKED, "busy"),
            (rusqlite::ffi::SQLITE_IOERR_READ, "database"),
            (rusqlite::ffi::SQLITE_CORRUPT, "database_corrupt"),
        ] {
            let e = rusqlite::Error::SqliteFailure(rusqlite::ffi::Error::new(sqlite), None);
            assert_eq!(Error::from(e).code(), code, "{sqlite}");
        }
        assert_eq!(Error::NotFound("x".into()).code(), "not_found");
        assert_eq!(
            Error::Library(pa_library::Error::ForeignDatabase { legacy_v0: true }).code(),
            "foreign_database"
        );
    }
}
