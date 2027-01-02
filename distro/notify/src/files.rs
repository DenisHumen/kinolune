// SPDX-License-Identifier: MPL-2.0

//! Files that several programs share: locks, and new contents that appear in
//! one step.

use std::{
    fs::{self, DirBuilder, File, OpenOptions, Permissions},
    io::{self, ErrorKind, Write},
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
    path::Path,
};

use crate::error::{Error, Result};

pub fn exists(path: impl AsRef<Path>) -> bool {
    path.as_ref().metadata().is_ok()
}

/// The name of a file without its folder; "." for no path at all, as the
/// other programs of the system call it.
pub fn base(path: &str) -> &str {
    if path.is_empty() {
        return ".";
    }
    match path.trim_end_matches('/') {
        "" => "/",
        path => path.rsplit('/').next().unwrap_or(path),
    }
}

/// The folder of a file.
pub fn dir(path: &str) -> &str {
    path.rsplit_once('/').map_or(".", |(dir, _)| dir)
}

/// The path without links, if it leads anywhere.
pub fn real(path: &str) -> io::Result<String> {
    Ok(fs::canonicalize(path)?.to_string_lossy().into_owned())
}

/// The text of a file, `None` when it cannot be read.
pub fn text(path: &str) -> Option<String> {
    let data = fs::read(path).ok()?;
    Some(String::from_utf8_lossy(&data).into_owned())
}

/// The contents of a file, `None` when there is none.
pub fn read(path: &str) -> Result<Option<Vec<u8>>> {
    match fs::read(path) {
        Ok(data) => Ok(Some(data)),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(None),
        Err(e) => Err(Error::io("open", path, &e)),
    }
}

/// Names in a folder in order, without the folder; none when it is not there.
pub fn names(dir: &str) -> Vec<String> {
    let Ok(all) = fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut out: Vec<_> = all
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .collect();
    out.sort();
    out
}

pub fn make_dir(dir: &str, mode: u32) -> Result<()> {
    DirBuilder::new()
        .recursive(true)
        .mode(mode)
        .create(dir)
        .map_err(|e| Error::io("mkdir", dir, &e))
}

/// A new or emptied file; `mode` is for a new one and the umask applies.
fn create(path: &str, mode: u32) -> Result<File> {
    OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(mode)
        .open(path)
        .map_err(|e| Error::io("open", path, &e))
}

pub fn write(path: &str, data: &[u8], mode: u32) -> Result<()> {
    create(path, mode)?
        .write_all(data)
        .map_err(|e| Error::io("write", path, &e))
}

pub fn rename(from: &str, to: &str) -> Result<()> {
    fs::rename(from, to).map_err(|e| Error::io("rename", from, &e))
}

/// Puts a written file in its place, and there it is after a power cut too:
/// without the folder on the disk the old file comes back.
pub fn rename_synced(from: &str, to: &str) -> Result<()> {
    rename(from, to)?;
    File::open(dir(to))
        .and_then(|d| d.sync_all())
        .map_err(|e| Error::io("sync", dir(to), &e))
}

/// Writes `data` to `tmp`, waits until it is on the disk.
pub fn write_synced(tmp: &str, data: &[u8], mode: u32) -> Result<()> {
    let mut f = create(tmp, mode)?;
    f.write_all(data)
        .and_then(|()| f.sync_all())
        .map_err(|e| Error::io("write", tmp, &e))
}

/// A new file next to others that only its owner can read. It is removed
/// unless it is put in its place.
pub struct Temp {
    path: String,
    file: File,
    kept: bool,
}

impl Temp {
    pub fn new(dir: &str, prefix: &str) -> Result<Self> {
        loop {
            let path = format!("{dir}/{prefix}{}", hex(4)?);
            match OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(&path)
            {
                Ok(file) => {
                    return Ok(Self {
                        path,
                        file,
                        kept: false,
                    });
                }
                Err(e) if e.kind() == ErrorKind::AlreadyExists => {}
                Err(e) => return Err(Error::io("open", path, &e)),
            }
        }
    }

    /// Writes `data`, gives the file `mode` whatever the umask and puts it at
    /// `path`; `sync`: so that a power cut does not bring the old one back.
    pub fn put(mut self, path: &str, data: &[u8], mode: u32, sync: bool) -> Result<()> {
        self.file
            .write_all(data)
            .and_then(|()| self.file.set_permissions(Permissions::from_mode(mode)))
            .and_then(|()| if sync { self.file.sync_all() } else { Ok(()) })
            .map_err(|e| Error::io("write", &self.path, &e))?;
        if sync {
            rename_synced(&self.path, path)?;
        } else {
            rename(&self.path, path)?;
        }
        self.kept = true;
        Ok(())
    }
}

impl Drop for Temp {
    fn drop(&mut self) {
        if !self.kept {
            let _ = fs::remove_file(&self.path);
        }
    }
}

/// Opens the file of a lock. It never follows a link when `own` is set: root
/// opens files there in a folder that others can write to.
pub fn open_lock(path: &str, mode: u32, own: bool) -> Result<File> {
    OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(mode)
        .custom_flags(if own { libc::O_NOFOLLOW } else { 0 })
        .open(path)
        .map_err(|e| Error::io("open", path, &e))
}

/// Waits for the lock at `path` and holds it until the file is dropped.
pub fn lock(path: &str, mode: u32, own: bool) -> Result<File> {
    let f = open_lock(path, mode, own)?;
    f.lock().map_err(|e| Error::io("lock", path, &e))?;
    Ok(f)
}

/// `bytes` random bytes as hex digits.
pub fn hex(bytes: usize) -> Result<String> {
    let mut b = vec![0; bytes];
    getrandom::fill(&mut b).map_err(|e| Error::new(format!("no random numbers: {e}")))?;
    Ok(b.iter().map(|x| format!("{x:02x}")).collect())
}

#[cfg(test)]
mod tests {
    use super::base;

    #[test]
    fn names_of_paths() {
        for (path, want) in [
            ("/dev/md/tank", "tank"),
            ("tank", "tank"),
            ("/dev/md/", "md"),
            ("", "."),
            ("//", "/"),
        ] {
            assert_eq!(base(path), want, "{path:?}");
        }
    }
}
