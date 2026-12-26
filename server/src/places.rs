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
//!   ([`opening`]): an empty list would tell nobody why it is empty.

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

/// Set by the installer: how the person of this computer runs `setfacl`.
/// `sudo` (also when it is not set), `root` (there is no sudo) or `off`: the
/// number of the server's account belongs to somebody else here, or the
/// folders belong to a virtual machine, so there is no command to show.
pub const ENV_PASS: &str = "ALPHA_MEDIA_PASS";
/// Set by the installer: the command that installed the server, for its
/// options (`--media`, `--whole-computer`).
pub const ENV_INSTALL_COMMAND: &str = "ALPHA_MEDIA_INSTALL_COMMAND";

/// What opens a closed folder or file.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Opening {
    /// The command for a terminal of this computer.
    pub command: Option<String>,
    /// The disk has no lists of rights (FAT, a network folder): no command
    /// helps, it has to be mounted so that others may read it.
    pub disk: bool,
}

/// An entry of a list of rights: tag, rights, user or group.
type Entry = (u16, u16, u32);
const NAMED_USER: u16 = 0x02;
const GROUP: u16 = 0x04;
const NAMED_GROUP: u16 = 0x08;
const MASK: u16 = 0x10;

/// The list of rights of `path` (`system.posix_acl_access`), empty if it has
/// only the ordinary ones. `None`: its disk has no such lists.
#[cfg(target_os = "linux")]
fn rights(path: &Path) -> Option<Vec<Entry>> {
    use std::os::unix::ffi::OsStrExt;
    let c = std::ffi::CString::new(path.as_os_str().as_bytes()).ok()?;
    let mut raw = vec![0u8; 64 * 1024];
    // SAFETY: C strings and a buffer with its length.
    let n = unsafe {
        libc::getxattr(
            c.as_ptr(),
            c"system.posix_acl_access".as_ptr(),
            raw.as_mut_ptr().cast(),
            raw.len(),
        )
    };
    match usize::try_from(n) {
        Ok(n) => Some(entries(&raw[..n])),
        Err(_) => match std::io::Error::last_os_error().raw_os_error() {
            // Refused, though the way to the folder is open: a FUSE disk of
            // another user.
            Some(libc::EOPNOTSUPP | libc::EACCES) => None,
            _ => Some(Vec::new()),
        },
    }
}

#[cfg(not(target_os = "linux"))]
fn rights(_: &Path) -> Option<Vec<Entry>> {
    Some(Vec::new())
}

/// The attribute: a version of 4 bytes, then entries of 8.
#[cfg_attr(not(target_os = "linux"), allow(dead_code))]
fn entries(raw: &[u8]) -> Vec<Entry> {
    raw.get(4..)
        .unwrap_or_default()
        .as_chunks::<8>()
        .0
        .iter()
        .map(|e| {
            (
                u16::from_le_bytes([e[0], e[1]]),
                u16::from_le_bytes([e[2], e[3]]),
                u32::from_le_bytes([e[4], e[5], e[6], e[7]]),
            )
        })
        .collect()
}

/// `setfacl` lifts the mask, and entries that `chmod 700` holds back would
/// work again: somebody who was shut out would be let in together with the
/// server. So the command also cuts them down to what works now.
fn held_back(entries: &[Entry], account: &str) -> String {
    let Some(mask) = entries.iter().find(|e| e.0 == MASK).map(|e| e.1) else {
        return String::new();
    };
    let mut out = String::new();
    for &(tag, perm, id) in entries {
        let works = perm & mask;
        let who = match tag {
            NAMED_USER if id.to_string() != account => format!("u:{id}"),
            NAMED_GROUP => format!("g:{id}"),
            GROUP => "g:".to_owned(),
            _ => continue,
        };
        if works != perm {
            let bit = |b: u16, c: char| if works & b == 0 { '-' } else { c };
            out.push_str(&format!(
                "{who}:{}{}{},",
                bit(4, 'r'),
                bit(2, 'w'),
                bit(1, 'x')
            ));
        }
    }
    out
}

/// What lets the server read `path`, a folder or a file, and nothing else:
/// one entry on itself, what is inside keeps its own rights.
pub fn opening(path: &Path) -> Opening {
    let how = std::env::var(ENV_PASS).unwrap_or_default();
    opening_with(path, account().as_deref(), &how)
}

fn opening_with(path: &Path, account: Option<&str>, how: &str) -> Opening {
    let Some(account) = account else {
        return Opening::default();
    };
    let Some(entries) = rights(path) else {
        return Opening {
            command: None,
            disk: true,
        };
    };
    // Shown to be copied into a terminal: nothing in a name may act there.
    let name = path
        .to_str()
        .filter(|p| how != "off" && !p.chars().any(char::is_control));
    let command = name.map(|name| {
        format!(
            "{}setfacl -m {}u:{account}:{} '{}'",
            if how == "root" { "" } else { "sudo " },
            held_back(&entries, account),
            if path.is_file() { "r" } else { "rx" },
            name.replace('\'', "'\\''")
        )
    });
    Opening {
        command,
        disk: false,
    }
}

/// Whether the server lacks the rights to read the file `path`.
pub fn is_closed_file(path: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::ffi::OsStrExt;
        let Ok(c) = std::ffi::CString::new(path.as_os_str().as_bytes()) else {
            return false;
        };
        // SAFETY: a C string and a flag.
        let refused = unsafe { libc::access(c.as_ptr(), libc::R_OK) } != 0;
        refused && std::io::Error::last_os_error().kind() == ErrorKind::PermissionDenied
    }
    #[cfg(not(unix))]
    {
        let _ = path;
        false
    }
}

/// A library folder that was chosen in the app is kept as its real place. A
/// link in its way since then leads somewhere nobody chose.
pub fn is_moved(root: &Path) -> bool {
    std::fs::canonicalize(root).is_ok_and(|real| real != root)
}

/// The folders the last scan of each library had no rights to read. In
/// memory: every library is scanned when the server starts.
#[derive(Clone, Default)]
pub struct Closed {
    /// By library: how many, and the first one, relative to its folder.
    of: Arc<Mutex<HashMap<i64, (u64, String)>>>,
    /// By library: how many of its files, and the first one. Filled when
    /// somebody asks, once after every scan.
    files: Arc<Mutex<HashMap<i64, (u64, PathBuf)>>>,
}

impl Closed {
    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<i64, (u64, String)>> {
        self.of.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// How many folders of library `id` are closed, and the first one.
    pub fn get(&self, id: i64) -> Option<(u64, String)> {
        self.lock().get(&id).cloned()
    }

    /// How many files of library `id` are closed, and the first one, if they
    /// were looked at since the last scan.
    pub fn files(&self, id: i64) -> Option<(u64, PathBuf)> {
        let files = self.files.lock().unwrap_or_else(PoisonError::into_inner);
        files.get(&id).cloned()
    }

    /// Keeps what [`files`](Self::files) tells.
    pub fn set_files(&self, id: i64, closed: (u64, PathBuf)) {
        let mut files = self.files.lock().unwrap_or_else(PoisonError::into_inner);
        files.insert(id, closed);
    }

    /// The files of library `id`, or of every one, have to be looked at.
    pub fn forget_files(&self, id: Option<i64>) {
        let mut files = self.files.lock().unwrap_or_else(PoisonError::into_inner);
        match id {
            Some(id) => {
                files.remove(&id);
            }
            None => files.clear(),
        }
    }

    /// Forgets what is known of library `id`: it is about to be scanned.
    pub fn forget(&self, id: i64) {
        self.lock().remove(&id);
        self.forget_files(Some(id));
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
        self.closed.forget_files(self.library);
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
        let command = |p: &str, how: &str| opening_with(Path::new(p), Some("10001"), how).command;
        assert_eq!(
            command("/home/an'na/$(x) films", "").unwrap(),
            r"sudo setfacl -m u:10001:rx '/home/an'\''na/$(x) films'"
        );
        assert_eq!(
            command("/home/anna", "root").unwrap(),
            "setfacl -m u:10001:rx '/home/anna'",
            "a computer without sudo"
        );
        assert_eq!(command("/home/anna", "off"), None);
        assert_eq!(command("/home/a\nb", ""), None);
        let dir = tempfile::tempdir().unwrap();
        let film = dir.path().join("a.mkv");
        std::fs::write(&film, b"1").unwrap();
        assert!(
            command(film.to_str().unwrap(), "")
                .unwrap()
                .contains(" u:10001:r '")
        );
    }

    #[test]
    fn the_command_wakes_nobody_up() {
        // chmod 700 on a folder with user:1001:rwx, group::r-x, our old
        // entry and the mask.
        let old = [
            (0x01, 7, u32::MAX),
            (NAMED_USER, 7, 1001),
            (NAMED_USER, 5, 10001),
            (GROUP, 5, u32::MAX),
            (NAMED_GROUP, 4, 50),
            (MASK, 0, u32::MAX),
            (0x20, 0, u32::MAX),
        ];
        assert_eq!(held_back(&old, "10001"), "u:1001:---,g::---,g:50:---,");
        let mut open = old;
        open[5].1 = 5;
        assert_eq!(
            held_back(&open, "10001"),
            "u:1001:r-x,",
            "only what is held"
        );
        assert_eq!(held_back(&[], "10001"), "");
        // As the kernel writes it.
        let raw = [2, 0, 0, 0, 2, 0, 7, 0, 0xe9, 3, 0, 0];
        assert_eq!(entries(&raw), [(NAMED_USER, 7, 1001)]);
        assert_eq!(entries(&[]), []);
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn a_disk_without_lists_of_rights_gets_no_command() {
        // procfs has none, like FAT.
        let o = opening_with(Path::new("/proc/self"), Some("10001"), "");
        assert_eq!((o.command, o.disk), (None, true));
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
