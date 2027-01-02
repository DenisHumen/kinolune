// SPDX-License-Identifier: MPL-2.0
//! Personal files on the own server (SRV-039, docs/design/personal).
//!
//! The vault runs as a program and an account of its own. The media server
//! passes requests to it and is not believed: whoever is at the other end
//! proves with every opening that they may.
//!
//! - **People.** Each has a lock of their own, a PIN or a password, and a
//!   recovery code. An account with Google or Apple is not a person here:
//!   two people of one account share nothing.
//! - **Opening.** With the lock, sealed so that only the vault reads it, or
//!   with the key of a device that was let in before; the device keeps that
//!   key behind a face or a finger. Every proof answers a [`Challenge`] that
//!   works once, so a recorded one is worth nothing.
//! - **Asking.** A television asks ([`Vault::ask`]), a phone answers
//!   ([`Vault::answer`]); the lock entered meanwhile takes the question back.
//! - **Rights.** Nobody but the owner sees anything until the owner says so,
//!   for everything or one folder, to look or to change.
//! - **Files** lie encrypted in pieces, each file with a key of its own; so
//!   do names and tags. A copy of the disk without the key file is noise.
//!
//! What it cannot do: whoever administers the computer itself reads the
//! memory of every program on it, this one included. And while the files are
//! open on a device of the owner, they pass through the media server.

mod crypt;
mod files;
mod people;

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::{Connection, OptionalExtension, params};

pub use crypt::{PublicKey, Sealed, proof, seal};
pub use files::{Grant, Item, PIECE, Role, Upload};
pub use people::{AskState, Asked, Challenge, DeviceInfo, Lock, Pending, Purpose, Session};

/// Why the vault said no.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// The same answer for a wrong lock, an unknown person and a used
    /// challenge: the difference is nobody's business.
    #[error("not opened")]
    Refused,
    /// Too many wrong locks; milliseconds until the next try.
    #[error("too many tries, wait {0} ms")]
    Wait(i64),
    /// The session is over or was never there.
    #[error("closed")]
    Closed,
    /// Not there, or not for this person.
    #[error("not found")]
    NotFound,
    /// Seen, but may not be changed by this person.
    #[error("may only look")]
    ReadOnly,
    #[error("there is one of this name already")]
    Exists,
    #[error("not valid: {0}")]
    Invalid(&'static str),
    /// The data is there and its key file is not, or is another one.
    #[error("the key of the vault is missing")]
    KeyNeeded,
    /// A file or a row was changed behind the vault's back.
    #[error("damaged")]
    Damaged,
    #[error("storage: {0}")]
    Io(#[from] std::io::Error),
    #[error("database: {0}")]
    Db(#[from] rusqlite::Error),
}

type Result<T, E = Error> = std::result::Result<T, E>;
type Clock = Box<dyn Fn() -> i64 + Send + Sync>;

struct Inner {
    conn: Connection,
    sessions: HashMap<[u8; 32], people::Open>,
    challenges: HashMap<[u8; 32], people::Given>,
    asks: HashMap<[u8; 16], people::Ask>,
}

/// The vault in one folder.
pub struct Vault {
    dir: PathBuf,
    keys: crypt::Keys,
    clock: Clock,
    inner: Mutex<Inner>,
}

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS meta (name TEXT PRIMARY KEY, value BLOB NOT NULL) STRICT;
CREATE TABLE IF NOT EXISTS people (
    id TEXT PRIMARY KEY,
    lock_kind TEXT NOT NULL,
    lock_hash TEXT NOT NULL,
    recovery BLOB NOT NULL,
    fails INTEGER NOT NULL DEFAULT 0,
    wait_until INTEGER NOT NULL DEFAULT 0,
    space_key BLOB NOT NULL,
    root INTEGER NOT NULL
) STRICT;
CREATE TABLE IF NOT EXISTS devices (
    id TEXT PRIMARY KEY,
    person TEXT NOT NULL REFERENCES people(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    key BLOB NOT NULL,
    added INTEGER NOT NULL
) STRICT;
CREATE TABLE IF NOT EXISTS nodes (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    owner TEXT NOT NULL,
    parent INTEGER REFERENCES nodes(id) ON DELETE CASCADE,
    folder INTEGER NOT NULL,
    name BLOB NOT NULL,
    tags BLOB NOT NULL,
    size INTEGER NOT NULL DEFAULT 0,
    blob TEXT,
    blob_key BLOB,
    created INTEGER NOT NULL,
    changed INTEGER NOT NULL,
    trashed INTEGER
) STRICT;
CREATE INDEX IF NOT EXISTS nodes_parent ON nodes(parent);
CREATE INDEX IF NOT EXISTS nodes_trashed ON nodes(trashed) WHERE trashed IS NOT NULL;
CREATE TABLE IF NOT EXISTS stars (
    person TEXT NOT NULL,
    node INTEGER NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    PRIMARY KEY (person, node)
) STRICT, WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS grants (
    node INTEGER NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    person TEXT NOT NULL REFERENCES people(id) ON DELETE CASCADE,
    may_change INTEGER NOT NULL,
    PRIMARY KEY (node, person)
) STRICT, WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS uploads (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    person TEXT NOT NULL,
    parent INTEGER NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    mark TEXT NOT NULL,
    name BLOB NOT NULL,
    size INTEGER NOT NULL,
    got INTEGER NOT NULL DEFAULT 0,
    blob TEXT NOT NULL,
    blob_key BLOB NOT NULL,
    touched INTEGER NOT NULL,
    UNIQUE (person, parent, mark)
) STRICT;
";

impl Vault {
    /// Opens the vault in `dir`, or makes an empty one. `key_file` lies best
    /// on another volume: a copy of `dir` alone cannot be read.
    ///
    /// # Errors
    ///
    /// [`Error::KeyNeeded`] for data without its key: a new key is never
    /// made over existing data.
    pub fn open(dir: &Path, key_file: &Path) -> Result<Self> {
        Self::open_at(dir, key_file, || {
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
        })
    }

    /// [`Vault::open`] with a clock of the caller's (milliseconds).
    ///
    /// # Errors
    ///
    /// As [`Vault::open`].
    pub fn open_at(
        dir: &Path,
        key_file: &Path,
        clock: impl Fn() -> i64 + Send + Sync + 'static,
    ) -> Result<Self> {
        private_dir(dir)?;
        private_dir(&dir.join("files"))?;
        let db = dir.join("vault.db");
        let keys = crypt::Keys::load(key_file, !db.exists())?;
        if !db.exists() {
            crypt::private_file(&db)?;
        }
        let conn = Connection::open(&db)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "FULL")?;
        conn.pragma_update(None, "foreign_keys", true)?;
        conn.pragma_update(None, "secure_delete", true)?;
        conn.execute_batch(SCHEMA)?;
        let known: Option<Vec<u8>> = conn
            .query_row("SELECT value FROM meta WHERE name = 'key'", [], |r| {
                r.get(0)
            })
            .optional()?;
        match known {
            Some(mark) if mark == keys.mark() => {}
            Some(_) => return Err(Error::KeyNeeded),
            None => {
                conn.execute(
                    "INSERT INTO meta (name, value) VALUES ('key', ?1)",
                    params![keys.mark()],
                )?;
            }
        }
        Ok(Self {
            dir: dir.to_owned(),
            keys,
            clock: Box::new(clock),
            inner: Mutex::new(Inner {
                conn,
                sessions: HashMap::new(),
                challenges: HashMap::new(),
                asks: HashMap::new(),
            }),
        })
    }

    /// What a device seals a PIN or a password for. It remembers the first
    /// one it sees and refuses another.
    #[must_use]
    pub fn public_key(&self) -> PublicKey {
        self.keys.public()
    }

    fn now(&self) -> i64 {
        (self.clock)()
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// A folder nobody but this account looks into.
fn private_dir(dir: &Path) -> Result<()> {
    std::fs::create_dir_all(dir)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;
        // Fails for a folder of somebody else's: then it is not private.
        std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))?;
    }
    Ok(())
}
