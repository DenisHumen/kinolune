// SPDX-License-Identifier: MPL-2.0
//! The keeper: a second, tiny process that changes the folders of the
//! libraries for the server (SRV-030).
//!
//! The server reads films of a whole computer, talks to the network and runs
//! FFmpeg on files from anywhere, so it is an account of its own without the
//! right to change anything (SRV-028). Yet its owner deletes a film from the
//! app right after the install, with nothing to set up. Both hold because
//! the one who deletes is somebody else: the keeper has the right to change
//! files and nothing to do with the network, and it looks at every step
//! itself, whoever asks. Even a server that was broken into gets no further
//! than the films:
//!
//! - only media files and what goes with them (subtitles, pictures, NFO);
//! - never below a hidden folder or a folder of the system, never through a
//!   link;
//! - a folder goes only when it is empty, or to the trash with nothing but
//!   such files in it;
//! - what is written is the note in the trash that says where a file was, and
//!   a film sent from the app (SRV-037): it grows in a folder of its own and
//!   comes out whole, under a name nothing has yet.
//!
//! One JSON line asks, one answers ([`Ask`], [`Answer`]), over a socket that
//! only the server's own account can open.

use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::time::Duration;

use pa_vfs::files::{PART_SUFFIX, TRASH_DIR, TRASH_ORIGIN, UPLOADS_DIR};
use pa_vfs::{
    ByteSource, DirEntry, EntryKind, ErrorKind, LocalFs, Metadata, Vfs, VfsError, VfsPath, VfsWrite,
};
use serde::{Deserialize, Serialize};

/// Where the keeper of a container listens; set for the server it starts.
pub const ENV_SOCKET: &str = crate::config::ENV_KEEPER;
/// The longest line: two paths and a note.
const MAX_LINE: u64 = 64 * 1024;
/// The longest note in the trash: one path.
const MAX_NOTE: usize = 16 * 1024;
/// The longest piece of a film in one step.
pub(crate) const MAX_PIECE: u64 = 16 * 1024 * 1024;
/// Files looked at in a folder on its way to the trash.
const MAX_TREE: usize = 50_000;
/// Moving a film to another disk of a pool may take a while.
const ANSWER: Duration = Duration::from_secs(120);
/// The folder [`pa_vfs::files::writability`] makes and removes.
const PROBE: &str = ".kinolune-write-probe";

/// One step, in the library folder `root`.
#[derive(Debug, Clone, Serialize, Deserialize)]
struct Ask {
    root: PathBuf,
    #[serde(flatten)]
    step: Step,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "step", rename_all = "snake_case")]
enum Step {
    MakeFolder {
        path: String,
    },
    Note {
        path: String,
        text: String,
    },
    /// `len` bytes of a film follow the line.
    Write {
        path: String,
        offset: u64,
        len: u64,
    },
    Move {
        from: String,
        to: String,
    },
    RemoveFile {
        path: String,
    },
    RemoveFolder {
        path: String,
    },
}

#[derive(Debug, Serialize, Deserialize)]
struct Answer {
    /// `None`: done.
    error: Option<(Fault, String)>,
}

/// The kinds of errors the callers of a [`Vfs`] tell apart.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Fault {
    NotFound,
    Denied,
    Exists,
    InUse,
    ReadOnly,
    Unsupported,
    Other,
}

impl From<ErrorKind> for Fault {
    fn from(k: ErrorKind) -> Self {
        match k {
            ErrorKind::NotFound => Self::NotFound,
            ErrorKind::PermissionDenied => Self::Denied,
            ErrorKind::AlreadyExists => Self::Exists,
            ErrorKind::InUse => Self::InUse,
            ErrorKind::ReadOnly => Self::ReadOnly,
            ErrorKind::Unsupported => Self::Unsupported,
            _ => Self::Other,
        }
    }
}

impl From<Fault> for ErrorKind {
    fn from(f: Fault) -> Self {
        match f {
            Fault::NotFound => Self::NotFound,
            Fault::Denied => Self::PermissionDenied,
            Fault::Exists => Self::AlreadyExists,
            Fault::InUse => Self::InUse,
            Fault::ReadOnly => Self::ReadOnly,
            Fault::Unsupported => Self::Unsupported,
            Fault::Other => Self::Other,
        }
    }
}

// --- the keeper ---------------------------------------------------------------

fn denied(why: impl Into<String>) -> VfsError {
    VfsError::new(ErrorKind::PermissionDenied, why.into())
}

/// A film, a song, or what goes with one.
fn is_media(name: &str) -> bool {
    let name = name.strip_suffix(PART_SUFFIX).unwrap_or(name);
    pa_scanner::media_kind(name).is_some()
        || pa_scanner::is_disc_file(name)
        || pa_vfs::media_delete::is_accessory(name)
}

/// The library folder, if it can be one.
fn library(root: &Path) -> Result<LocalFs, VfsError> {
    let real = std::fs::canonicalize(root).map_err(|e| VfsError::from_io(e, "library"))?;
    if real != root
        || real.parent().is_none()
        || crate::places::is_system(&real)
        || crate::places::is_hidden(Path::new("/"), &real)
    {
        return Err(denied("not a folder of films"));
    }
    LocalFs::new(&real)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Place {
    Films,
    Trash,
    /// Where films sent from the app grow.
    Uploads,
}

/// Whether a step may touch `path`, and where that is: in the trash, among
/// the uploads or in plain folders, and no link on the way.
fn on_the_way(root: &Path, path: &VfsPath) -> Result<Place, VfsError> {
    let mut parts: Vec<&str> = path.components().collect();
    let Some(name) = parts.pop() else {
        return Err(denied("the library itself stays"));
    };
    // A disk mounted in the library has a trash of its own.
    let trash = parts.iter().position(|p| *p == TRASH_DIR);
    let in_trash = trash.is_some();
    let in_uploads = parts.last() == Some(&UPLOADS_DIR);
    let hidden = |(i, p): (usize, &&str)| {
        p.starts_with('.') && Some(i) != trash && !(in_uploads && i + 1 == parts.len())
    };
    if parts.iter().enumerate().any(hidden) {
        return Err(denied(format!("{path}: in a hidden folder")));
    }
    let own = in_trash || name == TRASH_DIR || name.starts_with(PROBE) || name == UPLOADS_DIR;
    if name.starts_with('.') && !own && !pa_vfs::media_delete::is_accessory(name) {
        return Err(denied(format!("{path}: hidden")));
    }
    let folder = parts.iter().fold(root.to_owned(), |dir, p| dir.join(p));
    let real = std::fs::canonicalize(&folder).map_err(|e| VfsError::from_io(e, path))?;
    if real != folder {
        return Err(denied(format!("{path}: behind a link")));
    }
    Ok(if in_trash {
        Place::Trash
    } else if in_uploads {
        Place::Uploads
    } else {
        Place::Films
    })
}

/// What was made belongs to whoever has the folder it is in, if the keeper
/// may give things away; where it may not, the group of the folder does.
fn hand_over(root: &Path, path: &VfsPath) {
    use std::os::unix::fs::MetadataExt as _;
    let made = path
        .components()
        .fold(root.to_owned(), |dir, p| dir.join(p));
    if let Some(Ok(folder)) = made.parent().map(std::fs::symlink_metadata) {
        let _ = std::os::unix::fs::lchown(&made, Some(folder.uid()), Some(folder.gid()));
    }
}

/// `path` holds media and what goes with it, and nothing else.
fn only_media(fs: &LocalFs, path: &VfsPath, left: &mut usize) -> Result<(), VfsError> {
    let name = path.components().last().unwrap_or_default();
    if fs.is_symlink(path)? {
        return Err(denied(format!("{path}: a link")));
    }
    if fs.stat(path)?.kind == EntryKind::Dir {
        for entry in fs.list(path)? {
            *left = left
                .checked_sub(1)
                .ok_or_else(|| denied(format!("{path}: too much in it")))?;
            only_media(fs, &entry.path, left)?;
        }
        return Ok(());
    }
    if is_media(name) {
        Ok(())
    } else {
        Err(denied(format!("{path}: not a film")))
    }
}

fn carry_out(ask: &Ask, data: &mut dyn Read) -> Result<(), VfsError> {
    let fs = library(&ask.root)?;
    let at = |path: &str| -> Result<(VfsPath, Place), VfsError> {
        let path = VfsPath::parse(path)?;
        let place = on_the_way(&ask.root, &path)?;
        Ok((path, place))
    };
    match &ask.step {
        Step::MakeFolder { path } => {
            let (path, _) = at(path)?;
            fs.create_dir(&path)?;
            hand_over(&ask.root, &path);
            Ok(())
        }
        Step::Write { path, offset, len } => {
            let (path, place) = at(path)?;
            let name = path.components().last().unwrap_or_default();
            if place != Place::Uploads
                || !name.ends_with(PART_SUFFIX)
                || !is_media(name)
                || *len > MAX_PIECE
            {
                return Err(denied(format!("{path}: not a film on its way")));
            }
            // A link would lead out of the folder.
            match fs.is_symlink(&path) {
                Ok(true) => return Err(denied(format!("{path}: a link"))),
                Err(e) if e.kind() != ErrorKind::NotFound => return Err(e),
                _ => {}
            }
            let n = fs.write_file(&path, *offset, data, *len)?;
            if *offset == 0 {
                hand_over(&ask.root, &path);
            }
            if n == *len {
                Ok(())
            } else {
                Err(VfsError::new(ErrorKind::Other, "the piece ended early"))
            }
        }
        Step::Note { path, text } => {
            let (path, place) = at(path)?;
            if place != Place::Trash
                || path.components().last() != Some(TRASH_ORIGIN)
                || text.len() > MAX_NOTE
            {
                return Err(denied(format!("{path}: not a note of the trash")));
            }
            let len = text.len() as u64;
            fs.write_file(&path, 0, &mut text.as_bytes(), len).map(drop)
        }
        Step::Move { from, to } => {
            let ((from, was), (to, will)) = (at(from)?, at(to)?);
            let allowed = matches!(
                (was, will),
                (Place::Films, Place::Trash) | (Place::Trash | Place::Uploads, Place::Films)
            );
            if !allowed {
                return Err(denied("only into the trash and out of it"));
            }
            // A half of a film would lie among the films.
            if was == Place::Uploads && to.as_str().ends_with(PART_SUFFIX) {
                return Err(denied(format!("{to}: not a film")));
            }
            only_media(&fs, &from, &mut MAX_TREE.clone())?;
            fs.rename(&from, &to)
        }
        Step::RemoveFile { path } => {
            let (path, place) = at(path)?;
            let name = path.components().last().unwrap_or_default();
            if !is_media(name) && !(place == Place::Trash && name == TRASH_ORIGIN) {
                return Err(denied(format!("{path}: not a film")));
            }
            fs.remove_file(&path)
        }
        // Only an empty one goes.
        Step::RemoveFolder { path } => fs.remove_dir(&at(path)?.0),
    }
}

/// The account at the other end of the socket.
#[cfg(target_os = "linux")]
fn caller(stream: &UnixStream) -> std::io::Result<libc::uid_t> {
    use std::os::fd::AsRawFd;
    let mut who = libc::ucred {
        pid: 0,
        uid: libc::uid_t::MAX,
        gid: 0,
    };
    let mut len = size_of::<libc::ucred>() as libc::socklen_t;
    // SAFETY: `who` and `len` live through the call and fit each other.
    let r = unsafe {
        libc::getsockopt(
            stream.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_PEERCRED,
            (&raw mut who).cast(),
            &raw mut len,
        )
    };
    if r == 0 {
        Ok(who.uid)
    } else {
        Err(std::io::Error::last_os_error())
    }
}

fn serve(stream: UnixStream) -> std::io::Result<()> {
    stream.set_read_timeout(Some(ANSWER))?;
    let mut out = stream.try_clone()?;
    let mut line = String::new();
    let mut asked = BufReader::new(stream);
    asked.by_ref().take(MAX_LINE).read_line(&mut line)?;
    let done = match serde_json::from_str::<Ask>(&line) {
        Ok(ask) => {
            let len = match ask.step {
                Step::Write { len, .. } => len.min(MAX_PIECE),
                _ => 0,
            };
            let mut data = asked.take(len);
            let done = carry_out(&ask, &mut data).inspect_err(|e| {
                if e.kind() == ErrorKind::PermissionDenied {
                    tracing::warn!(root = %ask.root.display(), "keeper: refused: {e}");
                }
            });
            // The one who asks sends all of it before it reads the answer.
            std::io::copy(&mut data, &mut std::io::sink())?;
            done
        }
        Err(e) => Err(VfsError::new(ErrorKind::Other, e.to_string())),
    };
    let answer = Answer {
        error: done.err().map(|e| (e.kind().into(), e.to_string())),
    };
    let mut line = serde_json::to_vec(&answer)?;
    line.push(b'\n');
    out.write_all(&line)
}

/// Serves the account `server` tells on `listener` until the process ends.
#[cfg(target_os = "linux")]
pub fn keep(listener: &UnixListener, server: impl Fn() -> Option<libc::uid_t>) -> ! {
    loop {
        let Ok((stream, _)) = listener.accept() else {
            std::thread::sleep(Duration::from_millis(100));
            continue;
        };
        let who = caller(&stream).ok();
        if who.is_none() || who != server() {
            tracing::warn!(uid = who, "keeper: somebody else asked");
            continue;
        }
        std::thread::spawn(move || {
            if let Err(e) = serve(stream) {
                tracing::debug!("keeper: {e}");
            }
        });
    }
}

/// Starts the keeper and gives up every right: what the image does when it is
/// started as root (`docker run` and Compose, nothing to set up).
///
/// The keeper stays root without any capability but the one to pass file
/// permissions, if the container has it; this process goes on as `uid`, in
/// the groups it was given (the video card), and cannot get anything back.
/// Must run before any thread. A server that is not root changes nothing: it
/// deletes where its own rights allow it.
///
/// # Errors
///
/// The rights could not be given up: the server must not go on.
#[cfg(target_os = "linux")]
pub fn split(uid: libc::uid_t, dir: &Path) -> std::io::Result<()> {
    use std::os::unix::fs::{MetadataExt, PermissionsExt};
    use std::os::unix::process::CommandExt;
    // SAFETY: only returns a number.
    if unsafe { libc::geteuid() } != 0 {
        return Ok(());
    }
    let check = |r: libc::c_int| {
        if r == 0 {
            Ok(())
        } else {
            Err(std::io::Error::last_os_error())
        }
    };
    // In a folder of the server's own, which nobody else can enter.
    let socket = dir.join("keeper.sock");
    let _ = std::fs::remove_file(&socket);
    let started = std::fs::metadata(dir).and_then(|m| {
        if m.uid() != uid {
            return Err(std::io::Error::other("the folder is not the server's"));
        }
        let listener = UnixListener::bind(&socket)?;
        std::fs::set_permissions(&socket, std::fs::Permissions::from_mode(0o666))?;
        std::process::Command::new("/proc/self/exe")
            .arg("keep-files")
            .arg(uid.to_string())
            .stdin(std::os::fd::OwnedFd::from(listener))
            .env_clear()
            .process_group(0)
            .spawn()
    });
    match started {
        // SAFETY: no other thread runs yet.
        Ok(_) => unsafe { std::env::set_var(ENV_SOCKET, &socket) },
        Err(e) => eprintln!("alpha-media: films cannot be deleted from the app: {e}"),
    }
    // SAFETY: plain system calls with numbers; each result is checked. Going
    // from root to another user takes every capability away for good.
    unsafe {
        check(libc::setresgid(uid, uid, uid))?;
        check(libc::setresuid(uid, uid, uid))?;
        check(libc::prctl(libc::PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0))?;
        if libc::setresuid(0, 0, 0) == 0 {
            return Err(std::io::Error::other("root came back"));
        }
    }
    Ok(())
}

/// The number of the account `user` (a name or a number), as the system knows
/// it now.
#[cfg(unix)]
pub(crate) fn uid_of(user: &str) -> Option<libc::uid_t> {
    if let Ok(number) = user.parse() {
        return Some(number);
    }
    let name = std::ffi::CString::new(user).ok()?;
    // SAFETY: an all-zero `passwd` is a valid value of the C struct.
    let mut entry: libc::passwd = unsafe { std::mem::zeroed() };
    let mut text = vec![0 as libc::c_char; 16 * 1024];
    let mut found = std::ptr::null_mut();
    // SAFETY: `name` is a C string, the buffers live through the call and
    // `text.len()` is the size of `text`.
    let r = unsafe {
        libc::getpwnam_r(
            name.as_ptr(),
            &raw mut entry,
            text.as_mut_ptr(),
            text.len(),
            &raw mut found,
        )
    };
    (r == 0 && !found.is_null()).then_some(entry.pw_uid)
}

/// The keeper as a service of its own: `user` (a name or a number) may ask at
/// `socket`. The name is looked up for every caller: on Kinolune OS the
/// account of the server is there only while the server runs, and may get
/// another number (`DynamicUser=`).
///
/// # Errors
///
/// The socket could not be made.
#[cfg(target_os = "linux")]
pub fn run_at(user: &str, socket: &Path) -> std::io::Result<std::convert::Infallible> {
    use std::os::unix::fs::PermissionsExt;
    let server = || uid_of(user);
    let _ = std::fs::remove_file(socket);
    let listener = UnixListener::bind(socket)?;
    // Everybody may knock; `keep` hears only `uid`.
    std::fs::set_permissions(socket, std::fs::Permissions::from_mode(0o666))?;
    keep(&listener, server)
}

/// The keeper of a container (`keep-files UID`): the socket comes as its
/// input. It ends with the server.
#[cfg(target_os = "linux")]
pub fn run(uid: libc::uid_t) -> ! {
    use std::os::fd::FromRawFd;
    // SAFETY: a signal when the parent is gone; the input is the listener
    // that `split` handed over, and nothing else uses it.
    let listener = unsafe {
        libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL);
        UnixListener::from_raw_fd(0)
    };
    keep(&listener, || Some(uid))
}

// --- the server's side --------------------------------------------------------

/// A library folder read by the server and changed by the keeper.
#[derive(Debug)]
pub struct KeptFs {
    root: PathBuf,
    fs: LocalFs,
    socket: PathBuf,
}

impl KeptFs {
    /// The folder `root`, changed through the keeper at `socket`.
    ///
    /// # Errors
    ///
    /// `root` is not a folder.
    pub fn new(root: &Path, socket: &Path) -> Result<Self, VfsError> {
        Ok(Self {
            root: std::fs::canonicalize(root).map_err(|e| VfsError::from_io(e, "library"))?,
            fs: LocalFs::new(root)?,
            socket: socket.to_owned(),
        })
    }

    fn ask(&self, step: Step) -> Result<(), VfsError> {
        self.ask_with(step, &mut std::io::empty())
    }

    /// [`ask`](Self::ask), with the bytes of the step.
    fn ask_with(&self, step: Step, data: &mut dyn Read) -> Result<(), VfsError> {
        // Not «read-only»: the folder may be fine, the helper is not (BUG-833).
        let lost = |e: std::io::Error| {
            let why = format!("the keeper does not answer: {e}");
            VfsError::new(ErrorKind::Unavailable, why)
        };
        let mut stream = UnixStream::connect(&self.socket).map_err(lost)?;
        stream.set_read_timeout(Some(ANSWER)).map_err(lost)?;
        let ask = Ask {
            root: self.root.clone(),
            step,
        };
        let mut line = serde_json::to_vec(&ask).map_err(|e| lost(e.into()))?;
        line.push(b'\n');
        stream.write_all(&line).map_err(lost)?;
        std::io::copy(data, &mut stream).map_err(lost)?;
        let mut answer = String::new();
        BufReader::new(stream.take(MAX_LINE))
            .read_line(&mut answer)
            .map_err(lost)?;
        let answer: Answer = serde_json::from_str(&answer).map_err(|e| lost(e.into()))?;
        match answer.error {
            None => Ok(()),
            Some((fault, why)) => Err(VfsError::new(fault.into(), why)),
        }
    }
}

impl Vfs for KeptFs {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        self.fs.list(dir)
    }
    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        self.fs.stat(path)
    }
    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        self.fs.open(path)
    }
    fn as_write(&self) -> Option<&dyn VfsWrite> {
        Some(self)
    }
    fn mounts(&self) -> Vec<VfsPath> {
        self.fs.mounts()
    }
}

impl VfsWrite for KeptFs {
    fn create_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.ask(Step::MakeFolder {
            path: path.to_string(),
        })
    }
    fn write_file(
        &self,
        path: &VfsPath,
        offset: u64,
        data: &mut dyn Read,
        len: u64,
    ) -> pa_vfs::Result<u64> {
        if path
            .parent()
            .is_some_and(|p| p.file_name() == Some(UPLOADS_DIR))
        {
            self.ask_with(
                Step::Write {
                    path: path.to_string(),
                    offset,
                    len,
                },
                &mut data.take(len),
            )?;
            return Ok(len);
        }
        let mut text = String::new();
        if offset > 0 || len > MAX_NOTE as u64 {
            return Err(denied(format!("{path}: the keeper writes no files")));
        }
        data.take(len)
            .read_to_string(&mut text)
            .map_err(|e| VfsError::from_io(e, path))?;
        let n = text.len() as u64;
        self.ask(Step::Note {
            path: path.to_string(),
            text,
        })?;
        Ok(n)
    }
    fn rename(&self, from: &VfsPath, to: &VfsPath) -> pa_vfs::Result<()> {
        self.ask(Step::Move {
            from: from.to_string(),
            to: to.to_string(),
        })
    }
    fn remove_file(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.ask(Step::RemoveFile {
            path: path.to_string(),
        })
    }
    fn remove_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.ask(Step::RemoveFolder {
            path: path.to_string(),
        })
    }
    fn is_symlink(&self, path: &VfsPath) -> pa_vfs::Result<bool> {
        self.fs.is_symlink(path)
    }
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::*;
    use pa_vfs::files::{self, Conflict};

    /// A library with a keeper, both in this process.
    fn library_with_keeper() -> (tempfile::TempDir, PathBuf, KeptFs) {
        // Not in a folder of the system: the keeper would refuse everything.
        let make = |dir: &Path| tempfile::Builder::new().prefix("films").tempdir_in(dir);
        let tmp = make(Path::new("/srv"))
            .or_else(|_| make(&std::env::current_dir().unwrap()))
            .unwrap();
        let root = std::fs::canonicalize(tmp.path()).unwrap().join("library");
        for (path, text) in [
            ("Dune (2021)/Dune.mkv", "film"),
            ("Dune (2021)/Dune.ru.srt", "words"),
            ("Dune (2021)/poster.jpg", "picture"),
            ("Taxes/2026.xlsx", "money"),
            ("Taxes/clip.mkv", "film"),
            (".ssh/id.mkv", "key"),
        ] {
            let path = root.join(path);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, text).unwrap();
        }
        let socket = tmp.path().join("keeper.sock");
        let listener = UnixListener::bind(&socket).unwrap();
        // SAFETY: only returns a number.
        let me = unsafe { libc::getuid() };
        std::thread::spawn(move || keep(&listener, move || Some(me)));
        let fs = KeptFs::new(&root, &socket).unwrap();
        (tmp, root, fs)
    }

    fn p(path: &str) -> VfsPath {
        VfsPath::parse(path).unwrap()
    }

    #[test]
    fn a_film_goes_to_the_trash_comes_back_and_goes_for_good() {
        let (_tmp, root, fs) = library_with_keeper();
        assert!(files::writability(&fs).unwrap());
        files::trash(&fs, &p("/Dune (2021)")).unwrap();
        assert!(!root.join("Dune (2021)").exists());
        let item = files::list_trash(&fs).unwrap().remove(0);
        assert_eq!(item.original, p("/Dune (2021)"));
        files::restore(&fs, &item.id, Conflict::Skip).unwrap();
        assert!(root.join("Dune (2021)/Dune.ru.srt").exists());

        files::delete_permanently(&fs, &p("/Dune (2021)")).unwrap();
        assert!(!root.join("Dune (2021)").exists());
        // The trash of a disk mounted in the library.
        for folder in ["/Taxes/.kinolune-trash", "/Taxes/.kinolune-trash/1-a"] {
            fs.create_dir(&p(folder)).unwrap();
        }
        let (film, there) = (
            p("/Taxes/clip.mkv"),
            p("/Taxes/.kinolune-trash/1-a/clip.mkv"),
        );
        fs.rename(&film, &there).unwrap();
        fs.rename(&there, &film).unwrap();

        files::trash(&fs, &p("/Taxes/clip.mkv")).unwrap();
        assert_eq!(files::empty_trash(&fs).unwrap(), 1);
        assert!(files::list_trash(&fs).unwrap().is_empty());
    }

    /// SRV-037: a film grows among the uploads and comes out whole.
    /// BUG-833: a helper that does not run is not a folder that is read-only.
    #[test]
    fn a_keeper_that_is_away_says_nothing_of_the_folder() {
        let dir = tempfile::tempdir().unwrap();
        let fs = KeptFs::new(dir.path(), &dir.path().join("no-such.sock")).unwrap();
        let e = files::writability(&fs).unwrap_err();
        assert_eq!(e.kind(), ErrorKind::Unavailable, "{e}");
    }

    #[test]
    fn a_film_sent_in_pieces_lands_among_the_films() {
        let (_tmp, root, fs) = library_with_keeper();
        let part = p("/.kinolune-uploads/0a1b.mkv.part");
        fs.create_dir(&p("/.kinolune-uploads")).unwrap();
        // More than the buffers of the socket hold.
        let film: Vec<u8> = (0..3_000_000u32).map(|i| (i % 251) as u8).collect();
        for (i, piece) in film.chunks(1_000_000).enumerate() {
            let n = piece.len() as u64;
            fs.write_file(&part, i as u64 * 1_000_000, &mut &*piece, n)
                .unwrap();
        }
        // Not at its end.
        fs.write_file(&part, 7, &mut &film[..9], 9).unwrap_err();
        fs.create_dir(&p("/Heat (1995)")).unwrap();
        fs.rename(&part, &p("/Heat (1995)/Heat.mkv")).unwrap();
        assert_eq!(
            std::fs::read(root.join("Heat (1995)/Heat.mkv")).unwrap(),
            film
        );
    }

    #[test]
    fn nothing_but_a_film_on_its_way_is_written() {
        let (tmp, root, fs) = library_with_keeper();
        fs.create_dir(&p("/.kinolune-uploads")).unwrap();
        let outside = tmp.path().join("outside.mkv.part");
        std::fs::write(&outside, "x").unwrap();
        std::os::unix::fs::symlink(&outside, root.join(".kinolune-uploads/l.mkv.part")).unwrap();
        // The refusal is heard although megabytes were sent.
        let big = vec![0u8; 2_000_000];
        for path in [
            "/.kinolune-uploads/run.sh.part",
            "/.kinolune-uploads/film.mkv",
            "/.kinolune-uploads/l.mkv.part",
            "/.kinolune-uploads/a/b.mkv.part",
            "/.kinolune-uploads/.ssh.part",
            "/.ssh/.kinolune-uploads/a.mkv.part",
        ] {
            let e = fs
                .write_file(&p(path), 0, &mut &*big, big.len() as u64)
                .expect_err(path);
            assert_eq!(e.kind(), ErrorKind::PermissionDenied, "{path}: {e}");
        }
        assert_eq!(std::fs::read(&outside).unwrap(), b"x");
        let part = p("/.kinolune-uploads/ok.mkv.part");
        fs.write_file(&part, 0, &mut "film".as_bytes(), 4).unwrap();
        for to in [
            "/Taxes/clip.mkv",
            "/Taxes/half.mkv.part",
            "/.ssh/film.mkv",
            "/.kinolune-trash/film.mkv",
        ] {
            fs.rename(&part, &p(to)).expect_err(to);
        }
        // And no film is taken from the library into the uploads.
        fs.rename(&p("/Taxes/clip.mkv"), &p("/.kinolune-uploads/c.mkv.part"))
            .unwrap_err();
        assert_eq!(std::fs::read(root.join("Taxes/clip.mkv")).unwrap(), b"film");
    }

    /// What a server that was broken into may ask for, and does not get.
    #[test]
    fn the_keeper_gives_away_nothing_but_films() {
        let (tmp, root, fs) = library_with_keeper();
        let outside = tmp.path().join("outside");
        std::fs::create_dir(&outside).unwrap();
        std::fs::write(outside.join("film.mkv"), "x").unwrap();
        std::os::unix::fs::symlink(&outside, root.join("link")).unwrap();
        let refused = |what: &str, r: pa_vfs::Result<()>| {
            let e = r.expect_err(what);
            assert_eq!(e.kind(), ErrorKind::PermissionDenied, "{what}: {e}");
        };
        refused("a document", fs.remove_file(&p("/Taxes/2026.xlsx")));
        refused("a key", fs.remove_file(&p("/.ssh/id.mkv")));
        refused(
            "a trash in a hidden folder",
            fs.create_dir(&p("/.ssh/.kinolune-trash")),
        );
        refused("behind a link", fs.remove_file(&p("/link/film.mkv")));
        refused(
            "a folder with papers",
            files::trash(&fs, &p("/Taxes")).map(drop),
        );
        refused(
            "a rename",
            fs.rename(&p("/Taxes/clip.mkv"), &p("/Taxes/b.mkv")),
        );
        refused(
            "a file of its own",
            fs.write_file(&p("/Taxes/run.sh"), 0, &mut "x".as_bytes(), 1)
                .map(drop),
        );
        refused(
            "a film written over",
            fs.write_file(&p("/Taxes/clip.mkv"), 0, &mut "x".as_bytes(), 1)
                .map(drop),
        );
        fs.remove_dir(&p("/Taxes")).expect_err("not empty");
        for (root, path) in [
            ("/", "/x.mkv"),
            ("/etc", "/x.mkv"),
            ("/root/.ssh", "/x.mkv"),
        ] {
            let r = carry_out(
                &Ask {
                    root: root.into(),
                    step: Step::RemoveFile { path: path.into() },
                },
                &mut std::io::empty(),
            );
            assert!(r.is_err(), "{root}");
        }
        assert!(root.join("Taxes/2026.xlsx").exists() && root.join("Taxes/clip.mkv").exists());
        assert!(outside.join("film.mkv").exists() && root.join(".ssh/id.mkv").exists());
        // In the same place what is allowed works: it was no refusal of all.
        fs.remove_file(&p("/Dune (2021)/poster.jpg")).unwrap();
        assert!(!root.join("Dune (2021)/poster.jpg").exists());
        // Another account is not even heard.
        let socket = tmp.path().join("other.sock");
        let listener = UnixListener::bind(&socket).unwrap();
        std::thread::spawn(move || keep(&listener, || Some(54_321)));
        let other = KeptFs::new(&root, &socket).unwrap();
        other.remove_file(&p("/Taxes/clip.mkv")).unwrap_err();
        assert!(root.join("Taxes/clip.mkv").exists());
    }
}
