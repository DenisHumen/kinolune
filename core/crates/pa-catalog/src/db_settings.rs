// SPDX-License-Identifier: MPL-2.0
//! LIB-030 (1): the SQLite settings the durability of writes rests on, as
//! the open library connection sees them, for tests on each OS.

use pa_library::rusqlite;

use crate::{Catalog, Error};

/// LIB-030 (1): what the durability of writes rests on, for tests on each
/// OS. Read from the catalog's own connection ([`Catalog::db_settings`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DbSettings {
    /// `PRAGMA journal_mode`: `"wal"` for a library database.
    pub journal_mode: String,
    /// `PRAGMA synchronous`: 0 off, 1 normal, 2 full, 3 extra. Normal
    /// outside [`pa_library::durably`].
    pub synchronous: i64,
    /// `PRAGMA wal_autocheckpoint`: pages of log after which a commit moves
    /// the log into the file; 0 means never.
    pub wal_autocheckpoint: i64,
    /// `PRAGMA fullfsync` (Apple platforms: `F_FULLFSYNC` on commit).
    pub fullfsync: bool,
    /// `PRAGMA checkpoint_fullfsync` (Apple platforms: `F_FULLFSYNC` on
    /// checkpoint).
    pub checkpoint_fullfsync: bool,
    /// `select sqlite_version()`.
    pub sqlite_version: String,
}

impl Catalog {
    /// LIB-030 (1): what the durability of writes rests on, for tests on
    /// each OS: the journal mode, `synchronous`, the autocheckpoint size,
    /// the Apple full-sync flags and the SQLite version, as the catalog's
    /// own connection has them.
    pub fn db_settings(&self) -> Result<DbSettings, Error> {
        let conn = self.lock();
        let read = || -> rusqlite::Result<DbSettings> {
            let int = |name: &str| conn.pragma_query_value(None, name, |r| r.get::<_, i64>(0));
            Ok(DbSettings {
                journal_mode: conn
                    .pragma_query_value(None, "journal_mode", |r| r.get::<_, String>(0))?
                    .to_ascii_lowercase(),
                synchronous: int("synchronous")?,
                wal_autocheckpoint: int("wal_autocheckpoint")?,
                fullfsync: int("fullfsync")? != 0,
                checkpoint_fullfsync: int("checkpoint_fullfsync")? != 0,
                sqlite_version: conn.query_row("select sqlite_version()", [], |r| r.get(0))?,
            })
        };
        Ok(read().map_err(pa_library::Error::from)?)
    }
}
