// SPDX-License-Identifier: MPL-2.0
//! LIB-030 (1): one app process per library database. The app holds an
//! exclusive lock on `<database>.app-lock` while the library is open; a
//! second process (a second app started past the single-instance check of
//! the runner, `open -n` on macOS, a session without D-Bus on Linux) gets
//! `in_use` instead of writing into the same file. The lock is the
//! operating system's (`flock` / `LockFileEx`): it is gone when the process
//! ends, crashed or not, so a stale lock file never blocks the next start.
//!
//! Within one process the library may be opened more than once (a reopen
//! after a repair, tests): those share one lock, counted by an `Arc`.

use std::collections::HashMap;
use std::fs::{File, OpenOptions, TryLockError};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock, Weak};

/// The lock of one library database, held while any handle lives.
#[derive(Debug)]
pub(crate) struct AppLock {
    _file: File,
}

/// Why the lock was not taken.
#[derive(Debug)]
pub(crate) enum LockError {
    /// Another process has the library open.
    InUse,
    Io(std::io::Error),
}

fn held() -> &'static Mutex<HashMap<PathBuf, Weak<AppLock>>> {
    static HELD: OnceLock<Mutex<HashMap<PathBuf, Weak<AppLock>>>> = OnceLock::new();
    HELD.get_or_init(Mutex::default)
}

/// The lock file of the database at `db`.
pub(crate) fn lock_path(db: &Path) -> PathBuf {
    let mut name = db.as_os_str().to_owned();
    name.push(".app-lock");
    PathBuf::from(name)
}

/// Takes (or shares, in this process) the lock of the database at `db`.
pub(crate) fn lock(db: &Path) -> Result<Arc<AppLock>, LockError> {
    let path = lock_path(db);
    // The same file under another spelling is the same lock.
    let key = path
        .parent()
        .and_then(|d| d.canonicalize().ok())
        .and_then(|d| path.file_name().map(|n| d.join(n)))
        .unwrap_or_else(|| path.clone());
    let mut held = held().lock().unwrap_or_else(|e| e.into_inner());
    held.retain(|_, w| w.strong_count() > 0);
    if let Some(lock) = held.get(&key).and_then(Weak::upgrade) {
        return Ok(lock);
    }
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(&path)
        .map_err(LockError::Io)?;
    match file.try_lock() {
        Ok(()) => {}
        Err(TryLockError::WouldBlock) => return Err(LockError::InUse),
        Err(TryLockError::Error(e)) => return Err(LockError::Io(e)),
    }
    let lock = Arc::new(AppLock { _file: file });
    held.insert(key, Arc::downgrade(&lock));
    Ok(lock)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_process_shares_its_lock() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("library.db");
        let a = lock(&db).unwrap();
        let b = lock(&dir.path().join(".").join("library.db")).unwrap();
        assert!(Arc::ptr_eq(&a, &b));
    }

    /// Another open file description is what another process has: it is
    /// refused while the lock is held and gets it once it is released.
    #[test]
    fn another_holder_is_refused_until_the_lock_is_released() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("library.db");
        let other = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(lock_path(&db))
            .unwrap();
        other.try_lock().unwrap();
        assert!(matches!(lock(&db), Err(LockError::InUse)));
        other.unlock().unwrap();
        drop(other);
        let mine = lock(&db).unwrap();
        let again = OpenOptions::new().write(true).open(lock_path(&db)).unwrap();
        assert!(matches!(again.try_lock(), Err(TryLockError::WouldBlock)));
        drop(mine);
        again
            .try_lock()
            .expect("released when the last handle is gone");
    }
}
