// SPDX-License-Identifier: MPL-2.0
//! The program file the agent runs from, and its replacement by an update
//! (BUG-285). The agent lives until logout, so an update of the app must
//! not leave the old version running, nor let a click on its notice open
//! the old program.

use std::ffi::OsStr;
use std::fs::Metadata;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::SystemTime;

/// Variables of the AppImage runtime and our `AppRun`: they point into the
/// mount of the running copy, and a new one sets its own.
const APP_IMAGE_ENV: [&str; 5] = ["APPDIR", "APPIMAGE", "ARGV0", "OWD", "LIBMPV_LIBRARY_PATH"];

/// The file that starts this program: the AppImage when it runs from one
/// (the executable itself is inside a mount that goes away), else the
/// executable.
pub fn current() -> std::io::Result<PathBuf> {
    let exe = std::env::current_exe()?;
    let image = std::env::var_os("APPIMAGE");
    let dir = std::env::var_os("APPDIR");
    Ok(own_app_image(image.as_deref(), dir.as_deref(), &exe).unwrap_or(exe))
}

/// `$APPIMAGE` when `exe` is inside its `$APPDIR`. A program started from
/// another AppImage inherits both variables (BUG-286).
fn own_app_image(image: Option<&OsStr>, dir: Option<&OsStr>, exe: &Path) -> Option<PathBuf> {
    let image = image.filter(|v| !v.is_empty())?;
    let dir = Path::new(dir.filter(|v| !v.is_empty())?);
    let dir = dir.canonicalize().unwrap_or_else(|_| dir.to_owned());
    (dir.parent().is_some() && exe.starts_with(&dir)).then(|| image.into())
}

/// A command that starts `program` as a fresh copy.
pub fn command(program: &Path) -> Command {
    let mut command = Command::new(program);
    for name in APP_IMAGE_ENV {
        command.env_remove(name);
    }
    command
}

/// Keeps the open files of this process from the programs it starts. The
/// AppImage runtime leaves one end of a pipe open in the app and unmounts
/// the image when the last copy closes; a child would hold the old mount.
#[cfg(target_os = "linux")]
pub fn keep_files_private() {
    let Ok(dir) = std::fs::read_dir("/proc/self/fd") else {
        return;
    };
    let fds: Vec<libc::c_int> = dir
        .flatten()
        .filter_map(|e| e.file_name().to_str()?.parse().ok())
        .filter(|fd| *fd > 2)
        .collect();
    for fd in fds {
        // SAFETY: F_SETFD only changes a flag of the descriptor; a number
        // closed meanwhile gives EBADF.
        unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) };
    }
}

/// What makes a file on disk this very file.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Stamp {
    len: u64,
    modified: Option<SystemTime>,
    #[cfg(unix)]
    node: (u64, u64),
}

impl Stamp {
    fn of(path: &Path) -> Option<Self> {
        std::fs::metadata(path).ok().map(|m| Self::new(&m))
    }

    fn new(m: &Metadata) -> Self {
        #[cfg(unix)]
        use std::os::unix::fs::MetadataExt;
        Self {
            len: m.len(),
            modified: m.modified().ok(),
            #[cfg(unix)]
            node: (m.dev(), m.ino()),
        }
    }
}

/// What happened to the program file.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Change {
    /// Another file is in its place: the app was updated.
    Replaced,
    /// It is gone: the app was removed or moved.
    Removed,
}

/// Looks now and then whether the program file is still the same.
#[derive(Debug)]
pub struct Watch {
    path: PathBuf,
    started: Option<Stamp>,
    /// The other state the last look saw.
    seen: Option<Option<Stamp>>,
}

impl Watch {
    /// Watches `path` as it is now.
    pub fn new(path: impl Into<PathBuf>) -> Self {
        let path = path.into();
        Self {
            started: Stamp::of(&path),
            path,
            seen: None,
        }
    }

    /// A change that two looks in a row saw the same: a package manager
    /// puts the files of an update in place one by one.
    pub fn look(&mut self) -> Option<Change> {
        let now = Stamp::of(&self.path);
        if now == self.started {
            self.seen = None;
            return None;
        }
        if self.seen.as_ref() != Some(&now) {
            self.seen = Some(now);
            return None;
        }
        Some(if now.is_some() {
            Change::Replaced
        } else {
            Change::Removed
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_replaced_or_removed_file_is_noticed_at_the_second_look() {
        let dir = tempfile::tempdir().unwrap();
        let app = dir.path().join("Kinolune.AppImage");
        std::fs::write(&app, "old").unwrap();
        let mut watch = Watch::new(&app);
        assert_eq!((watch.look(), watch.look()), (None, None));

        // An update renames the new file over the old one.
        let update = dir.path().join(".update");
        std::fs::write(&update, "new").unwrap();
        std::fs::rename(&update, &app).unwrap();
        assert_eq!(watch.look(), None);
        assert_eq!(watch.look(), Some(Change::Replaced));

        // Replaced again between the looks: not settled yet.
        let mut watch = Watch::new(&app);
        std::fs::write(&app, "newer").unwrap();
        assert_eq!(watch.look(), None);
        std::fs::write(&app, "the newest").unwrap();
        assert_eq!(watch.look(), None);
        std::fs::remove_file(&app).unwrap();
        assert_eq!(watch.look(), None);
        assert_eq!(watch.look(), Some(Change::Removed));
    }

    #[test]
    fn only_the_app_image_it_runs_from_is_its_own() {
        let own = |image: &str, dir: &str, exe: &str| {
            own_app_image(
                Some(OsStr::new(image)),
                Some(OsStr::new(dir)),
                Path::new(exe),
            )
        };
        let exe = "/tmp/.mount_K/usr/lib/kinolune/kinolune";
        assert_eq!(
            own("/a/K.AppImage", "/tmp/.mount_K", exe),
            Some("/a/K.AppImage".into())
        );
        // Inherited from an editor that is an AppImage.
        let deb = "/opt/kinolune/kinolune";
        for dir in ["/tmp/.mount_E", "/opt/kino", "/", ""] {
            assert_eq!(own("/a/Editor.AppImage", dir, deb), None, "{dir}");
        }
        assert_eq!(own("", "/tmp/.mount_K", exe), None);
        assert_eq!(own_app_image(None, None, Path::new(exe)), None);
    }

    #[test]
    fn a_fresh_copy_gets_no_variables_of_the_old_mount() {
        let removed: Vec<_> = command(Path::new("/a/K.AppImage"))
            .get_envs()
            .filter(|(_, v)| v.is_none())
            .map(|(k, _)| k.to_owned())
            .collect();
        assert_eq!(removed.len(), APP_IMAGE_ENV.len());
        assert!(removed.contains(&"APPDIR".into()));
    }
}
