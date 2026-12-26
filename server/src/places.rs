// SPDX-License-Identifier: MPL-2.0
//! Which folders of the computer the server shows, takes as a library and
//! serves files from, and which of them it cannot read (SRV-028, ADR «Сервер
//! видит весь компьютер»).
//!
//! The server may see every folder of the computer. What it must not do with
//! that is decided here, on paths with links resolved:
//!
//! - folders of the system, hidden folders (`.ssh`, `.gnupg`, `.config`, …)
//!   and the server's own data are neither shown nor taken as a library;
//! - of a library, only media files outside hidden folders are served
//!   ([`servable`]), whatever a name or a link in the library promises;
//! - a folder without the rights to read it is said to be closed
//!   ([`is_closed`], [`closed_on_the_way`]), with the command that opens it
//!   ([`open_command`]): an empty list would tell nobody why it is empty.

use std::collections::HashMap;
use std::io::ErrorKind;
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};

use pa_catalog::ScanUpdate;

/// Top-level folders of a Linux disk (and a few of macOS) that belong to
/// the system. `var` and `run` hold folders of people too, see
/// [`is_system`].
const SYSTEM: &[&str] = &[
    "bin",
    "boot",
    "dev",
    "etc",
    "lib",
    "lib32",
    "lib64",
    "libx32",
    "lost+found",
    "nix",
    "proc",
    "root",
    "run",
    "sbin",
    "snap",
    "sys",
    "usr",
    "var",
    "Library",
    "System",
    "private",
];
/// Folders of people inside the folders of the system: disks a desktop
/// mounts, and the real place of `/home`, `/mnt`, `/media` and `/srv` on
/// image-based systems (Fedora Silverblue, Kinolune OS).
const PEOPLES: &[&str] = &[
    "/run/media",
    "/var/home",
    "/var/mnt",
    "/var/media",
    "/var/srv",
];
/// Not offered in the list of `/`, though nothing forbids them.
const DULL: &[&str] = &["tmp", "cdrom", "ostree", "sysroot"];

/// Whether canonical `path` is a folder of the system: nobody keeps films
/// there, and secrets of the computer are there. Windows has no such list.
pub fn is_system(path: &Path) -> bool {
    if cfg!(windows) {
        return false;
    }
    let mut parts = path.components().filter_map(|c| match c {
        Component::Normal(n) => n.to_str(),
        _ => None,
    });
    let Some(top) = parts.next() else {
        return false;
    };
    // macOS keeps /tmp and /var under /private.
    if top == "private" && matches!(parts.next(), Some("tmp" | "var")) {
        return false;
    }
    SYSTEM.contains(&top) && !PEOPLES.iter().any(|p| path.starts_with(p))
}

/// Whether the list of `/` leaves out `path`, right under it: a folder of
/// the system that holds none of people, or one where nobody looks.
pub fn is_dull(path: &Path) -> bool {
    let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");
    is_system(path) || DULL.contains(&name)
}

/// Whether a part of `path` below `root` is hidden (`.ssh`). `root` itself
/// may be: it was named by the owner.
pub fn is_hidden(root: &Path, path: &Path) -> bool {
    path.strip_prefix(root)
        .unwrap_or(path)
        .components()
        .any(|c| matches!(c, Component::Normal(n) if n.to_string_lossy().starts_with('.')))
}

/// Whether the canonical file `path` inside the canonical library folder
/// `root` may be given out: a media file, a subtitle, a picture or an NFO,
/// not in a hidden folder. The name is the real one: a link `film.mkv` to a
/// key is still a key.
pub fn servable(root: &Path, path: &Path) -> bool {
    use pa_scanner::structure::{IMAGE_EXTENSIONS, SUBTITLE_EXTENSIONS};
    let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
        return false;
    };
    let ext = name
        .rsplit_once('.')
        .map(|(_, e)| e.to_ascii_lowercase())
        .unwrap_or_default();
    let ext = ext.as_str();
    !is_hidden(root, path)
        && (pa_scanner::media_kind(name).is_some()
            || SUBTITLE_EXTENSIONS.contains(&ext)
            || IMAGE_EXTENSIONS.contains(&ext)
            || ext == "nfo")
}

/// Whether the server lacks the rights to list `dir` or to go into it.
/// Anything else that is wrong with it is not a matter of rights.
pub fn is_closed(dir: &Path) -> bool {
    let denied = |e: std::io::Error| e.kind() == ErrorKind::PermissionDenied;
    std::fs::read_dir(dir).is_err_and(denied)
        // Listed but not entered: the names of the films and nothing else.
        || std::fs::metadata(dir.join(".")).is_err_and(denied)
}

/// The first folder on the way to `dir`, or `dir` itself, that the server
/// may not enter: the one to open.
pub fn closed_on_the_way(dir: &Path) -> Option<PathBuf> {
    let denied = |p: &Path| {
        std::fs::metadata(p.join(".")).is_err_and(|e| e.kind() == ErrorKind::PermissionDenied)
    };
    let mut way: Vec<&Path> = dir.ancestors().collect();
    way.reverse();
    way.into_iter()
        .find(|p| denied(p))
        .map(Path::to_owned)
        .or_else(|| is_closed(dir).then(|| dir.to_owned()))
}

/// The system account the server runs as, for `setfacl`: its name, or its
/// number in a container, where the host does not know the name. `None` for
/// root and outside Linux.
pub fn account() -> Option<String> {
    #[cfg(target_os = "linux")]
    {
        // SAFETY: no arguments, always succeeds.
        let uid = unsafe { libc::geteuid() };
        if uid == 0 {
            return None;
        }
        let container = ["/.dockerenv", "/run/.containerenv"]
            .iter()
            .any(|p| Path::new(p).exists());
        let name = std::fs::read_to_string("/etc/passwd")
            .ok()
            .filter(|_| !container)
            .and_then(|users| {
                users.lines().find_map(|line| {
                    let mut f = line.split(':');
                    let name = f.next()?;
                    (f.nth(1)? == uid.to_string()).then(|| name.to_owned())
                })
            });
        Some(name.unwrap_or_else(|| uid.to_string()))
    }
    #[cfg(not(target_os = "linux"))]
    None
}

/// The command that lets the server into `dir` and nowhere else: one entry
/// on the folder itself, what is inside keeps its own rights.
pub fn open_command(dir: &Path) -> Option<String> {
    let account = account()?;
    let dir = dir.to_str()?;
    // Shown to be copied into a terminal: nothing in a name may act there.
    if dir.chars().any(char::is_control) {
        return None;
    }
    Some(format!(
        "sudo setfacl -m u:{account}:rx '{}'",
        dir.replace('\'', "'\\''")
    ))
}

/// The folders the last scan of each library had no rights to read. In
/// memory: every library is scanned when the server starts.
#[derive(Clone, Default)]
pub struct Closed {
    /// By library: how many, and the first one, relative to its folder.
    of: Arc<Mutex<HashMap<i64, (u64, String)>>>,
}

impl Closed {
    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<i64, (u64, String)>> {
        self.of.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// How many folders of library `id` are closed, and the first one.
    pub fn get(&self, id: i64) -> Option<(u64, String)> {
        self.lock().get(&id).cloned()
    }

    /// Forgets what is known of library `id`: it is about to be scanned.
    pub fn forget(&self, id: i64) {
        self.lock().remove(&id);
    }

    /// Follows a scan of library `library`, or of every one.
    pub fn follow(&self, library: Option<i64>) -> Following {
        Following {
            closed: self.clone(),
            library,
            seen: HashMap::new(),
        }
    }
}

/// What a running scan could not read, see [`Closed::follow`].
pub struct Following {
    closed: Closed,
    library: Option<i64>,
    seen: HashMap<i64, (u64, String)>,
}

impl Following {
    /// An update of the scan.
    pub fn note(&mut self, update: &ScanUpdate) {
        if let (Some(id), Some(dir)) = (update.source_id, &update.denied_dir) {
            self.seen
                .entry(id)
                .or_insert_with(|| (0, dir.trim_start_matches('/').to_owned()))
                .0 += 1;
        }
    }

    /// The scan ended: what it saw replaces what was known.
    pub fn done(self) {
        let mut of = self.closed.lock();
        match self.library {
            Some(id) => {
                of.remove(&id);
            }
            None => of.clear(),
        }
        of.extend(self.seen);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(unix)]
    #[test]
    fn folders_of_the_system_are_told_from_those_of_people() {
        for system in [
            "/etc",
            "/root",
            "/var/lib/docker",
            "/usr/share",
            "/run",
            "/run/user/1000",
            "/proc/1/root/home",
            "/nix/store",
        ] {
            assert!(is_system(Path::new(system)), "{system}");
        }
        for peoples in [
            "/",
            "/home/anna",
            "/run/media/anna/DISK",
            "/var/home/anna/Videos",
            "/var/srv/media",
            "/mnt",
            "/data",
            "/volume1/video",
            "/etcetera",
            "/home/etc",
        ] {
            assert!(!is_system(Path::new(peoples)), "{peoples}");
        }
        assert!(is_dull(Path::new("/tmp")));
        assert!(!is_dull(Path::new("/data")));
    }

    #[test]
    fn hidden_counts_below_the_root_only() {
        let root = Path::new("/mnt/.disk");
        assert!(!is_hidden(root, Path::new("/mnt/.disk/films/a.mkv")));
        assert!(is_hidden(root, Path::new("/mnt/.disk/.ssh/id")));
        assert!(is_hidden(
            Path::new("/"),
            Path::new("/home/anna/.config/x/a.mkv")
        ));
    }

    #[test]
    fn only_media_is_served() {
        let root = Path::new("/films");
        for good in [
            "a.mkv",
            "A.MP4",
            "b/c.srt",
            "poster.jpg",
            "movie.nfo",
            "x.flac",
            "d.iso",
        ] {
            assert!(servable(root, &root.join(good)), "{good}");
        }
        for bad in [
            "id_rsa",
            "notes.txt",
            ".env",
            "keys.kdbx",
            ".hidden.mkv",
            ".git/a.mkv",
            "logins.json",
            "list.m3u8",
            "mkv",
            "a.",
        ] {
            assert!(!servable(root, &root.join(bad)), "{bad}");
        }
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn the_command_is_safe_to_paste() {
        if account().is_none() {
            return; // root needs no command
        }
        let c = open_command(Path::new("/home/an'na/$(x) films")).unwrap();
        assert!(c.ends_with(r"'/home/an'\''na/$(x) films'"), "{c}");
        assert!(open_command(Path::new("/home/a\nb")).is_none());
    }

    #[test]
    fn a_scan_replaces_what_was_known() {
        let closed = Closed::default();
        let mut update = ScanUpdate::folder_denied(7, "/Private");
        let mut scan = closed.follow(None);
        scan.note(&update);
        update.denied_dir = Some("/Other".into());
        scan.note(&update);
        scan.done();
        assert_eq!(closed.get(7), Some((2, "Private".to_owned())));
        closed.follow(Some(8)).done();
        assert!(closed.get(7).is_some(), "a scan of another library");
        closed.follow(Some(7)).done();
        assert_eq!(closed.get(7), None);
    }
}
