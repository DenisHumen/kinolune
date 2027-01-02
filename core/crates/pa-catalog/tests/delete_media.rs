// SPDX-License-Identifier: MPL-2.0
//! «Удалить» in the app (LIB-029): a film in its own folder leaves with its
//! subtitles, cover and folder; an episode leaves its season until the last
//! one goes; a whole show; the trash keeps what went; the library forgets
//! it. Folder rules in detail: `pa_vfs::write_contract::delete_media`.

use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use pa_catalog::{Catalog, Connector, Error, ItemRef, Source, SourceOpener};
use pa_scanner::CancelToken;
use pa_vfs::media_delete::Reason;
use pa_vfs::{
    ByteSource, DeletionAnswer, DirEntry, ErrorKind, LocalFs, MediaDeleter, Metadata, Vfs,
    VfsError, VfsPath, VfsWrite, files,
};

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

fn small(root: &Path, rel: &str) {
    std::fs::write(root.join(rel), b"x").unwrap();
}

fn movie_titles(cat: &Catalog) -> Vec<String> {
    let mut t: Vec<_> = cat.movies().unwrap().into_iter().map(|m| m.title).collect();
    t.sort();
    t
}

fn id(item: &pa_catalog::Item) -> ItemRef {
    item.id
}

#[test]
fn films_episodes_and_shows_leave_the_source_and_the_library() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(&root, "Movies/Alpha Film (2001)/Alpha Film (2001).mkv", 1);
    small(&root, "Movies/Alpha Film (2001)/Alpha Film (2001).ru.srt");
    small(&root, "Movies/Alpha Film (2001)/poster.jpg");
    media(&root, "Movies/Beta Film 2002.mkv", 2);
    small(&root, "Movies/Beta Film 2002.srt");
    media(&root, "Movies/Delta Film 2004.mkv", 6);
    media(&root, "Shows/Gamma Show/Season 01/Gamma Show S01E01.mkv", 3);
    small(&root, "Shows/Gamma Show/Season 01/Gamma Show S01E01.srt");
    media(&root, "Shows/Gamma Show/Season 01/Gamma Show S01E02.mkv", 4);
    media(&root, "Shows/Gamma Show/Season 02/Gamma Show S02E01.mkv", 5);
    small(&root, "Shows/Gamma Show/tvshow.nfo");

    let cat = Catalog::open(dir.path().join("db/library.db")).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    assert_eq!(
        movie_titles(&cat),
        ["Alpha Film", "Beta Film", "Delta Film"]
    );

    // The plan is shown first and touches nothing.
    let alpha = cat.movies().unwrap();
    let alpha = alpha.iter().find(|m| m.title == "Alpha Film").unwrap();
    let plan = cat.plan_delete(&[id(alpha)]).unwrap();
    assert_eq!(plan.len(), 1);
    let entries = &plan[0].plan.entries;
    assert_eq!(entries.len(), 1, "{entries:?}");
    assert_eq!(entries[0].path.as_str(), "/Movies/Alpha Film (2001)");
    assert_eq!(entries[0].reason, Reason::EmptyFolder);
    assert!(root.join("Movies/Alpha Film (2001)").exists());

    // To the trash: the folder goes whole and the film leaves the library.
    let r = cat.delete_items(&[id(alpha)], false).unwrap();
    assert_eq!((r.entries, r.removed), (1, 1), "{r:?}");
    assert!(!root.join("Movies/Alpha Film (2001)").exists());
    assert_eq!(movie_titles(&cat), ["Beta Film", "Delta Film"]);
    let vfs = LocalFs::new(&root).unwrap();
    let trash = files::list_trash(&vfs).unwrap();
    assert_eq!(trash.len(), 1);
    assert_eq!(trash[0].original.as_str(), "/Movies/Alpha Film (2001)");

    // A film next to others: the file and its subtitles, the folder stays.
    let beta = cat.movies().unwrap();
    let beta = beta.iter().find(|m| m.title == "Beta Film").unwrap();
    let plan = cat.plan_delete(&[id(beta)]).unwrap();
    // The film and its subtitles, in bytes.
    assert_eq!(plan[0].plan.size(), 150_001);
    let r = cat.delete_items(&[id(beta)], true).unwrap();
    assert_eq!((r.entries, r.removed), (2, 1), "{r:?}");
    assert!(root.join("Movies").is_dir());
    assert!(!root.join("Movies/Beta Film 2002.srt").exists());
    assert!(root.join("Movies/Delta Film 2004.mkv").exists());
    assert_eq!(movie_titles(&cat), ["Delta Film"]);

    // One episode: the season keeps the other one.
    let show = cat.shows().unwrap()[0].clone();
    let eps = cat.episodes(id(&show)).unwrap();
    assert_eq!(eps.len(), 3);
    let first = eps
        .iter()
        .find(|e| e.episode == Some(1) && e.season == Some(1))
        .unwrap();
    cat.delete_items(&[id(first)], true).unwrap();
    let season1 = root.join("Shows/Gamma Show/Season 01");
    let mut left: Vec<_> = std::fs::read_dir(&season1)
        .unwrap()
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .collect();
    left.sort();
    assert_eq!(left, ["Gamma Show S01E02.mkv"]);
    assert_eq!(cat.episodes(id(&show)).unwrap().len(), 2);

    // The whole show: its folder goes with the info file, and so does
    // /Shows, empty now; the source root never goes.
    cat.delete_items(&[id(&show)], true).unwrap();
    assert!(!root.join("Shows").exists());
    assert!(cat.shows().unwrap().is_empty());
    assert!(root.join("Movies").is_dir());

    // The last film: /Movies goes, the root stays.
    let delta = cat.movies().unwrap()[0].clone();
    cat.delete_items(&[id(&delta)], true).unwrap();
    assert!(root.is_dir());
    assert_eq!(
        std::fs::read_dir(&root)
            .unwrap()
            .filter(|e| {
                !e.as_ref()
                    .unwrap()
                    .file_name()
                    .to_string_lossy()
                    .starts_with('.')
            })
            .count(),
        0
    );
}

/// [`LocalFs`] without the write side: a share this account may only read.
#[derive(Debug)]
struct ReadOnly(LocalFs);

impl Vfs for ReadOnly {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        self.0.list(dir)
    }
    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        self.0.stat(path)
    }
    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        self.0.open(path)
    }
}

/// Local folders; the source named "NAS" is read-only.
#[derive(Debug)]
struct NasReadOnly;

impl Connector for NasReadOnly {
    fn connect(&self, source: &Source) -> Result<Arc<dyn Vfs>, Error> {
        let fs = LocalFs::new(source.local_root.as_ref().unwrap())?;
        if source.name == "NAS" {
            Ok(Arc::new(ReadOnly(fs)))
        } else {
            Ok(Arc::new(fs))
        }
    }
}

/// Items on a writable folder and a read-only share (an album split
/// between a laptop and a NAS): the delete fails before anything goes from
/// either of them, and the library keeps both.
#[test]
fn a_read_only_source_stops_the_delete_before_any_source_is_touched() {
    let dir = tempfile::tempdir().unwrap();
    let laptop = dir.path().join("laptop");
    let nas = dir.path().join("nas");
    media(&laptop, "Movies/Alpha Film 2001.mkv", 1);
    small(&laptop, "Movies/Alpha Film 2001.srt");
    media(&nas, "Movies/Beta Film 2002.mkv", 2);

    let cat = Catalog::open(dir.path().join("db/library.db")).unwrap();
    cat.set_connector(Arc::new(NasReadOnly));
    // The writable source first: its files would go first.
    cat.add_source(None, "local", "Laptop", laptop.to_str().unwrap(), None)
        .unwrap();
    cat.add_source(None, "local", "NAS", nas.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    assert_eq!(movie_titles(&cat), ["Alpha Film", "Beta Film"]);

    let both: Vec<ItemRef> = cat.movies().unwrap().iter().map(id).collect();
    // The plan spans both sources and reads fine.
    assert_eq!(cat.plan_delete(&both).unwrap().len(), 2);
    for permanent in [false, true] {
        assert!(cat.delete_items(&both, permanent).is_err());
        assert!(laptop.join("Movies/Alpha Film 2001.mkv").is_file());
        assert!(laptop.join("Movies/Alpha Film 2001.srt").is_file());
        assert!(nas.join("Movies/Beta Film 2002.mkv").is_file());
        assert!(
            files::list_trash(&LocalFs::new(&laptop).unwrap())
                .unwrap()
                .is_empty()
        );
        assert_eq!(movie_titles(&cat), ["Alpha Film", "Beta Film"]);
    }
}

/// A library of two films: (folder, catalog, root of the source, db file).
fn two_films() -> (
    tempfile::TempDir,
    Catalog,
    std::path::PathBuf,
    std::path::PathBuf,
) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(&root, "Movies/Alpha Film (2001)/Alpha Film (2001).mkv", 1);
    media(&root, "Movies/Beta Film 2002.mkv", 2);
    let db = dir.path().join("library.db");
    let cat = Catalog::open(&db).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    (dir, cat, root, db)
}

fn film(cat: &Catalog, title: &str) -> ItemRef {
    let all = cat.movies().unwrap();
    id(all.iter().find(|m| m.title == title).unwrap())
}

/// BUG-126: the library is being written by others (sync from several
/// devices, then one long write past the usual 5 s wait): the delete waits
/// for its turn instead of failing with the files already gone.
#[test]
fn a_delete_waits_for_other_writers() {
    use std::sync::atomic::{AtomicBool, Ordering};
    let (_dir, cat, root, db) = two_films();
    let (alpha, beta) = (film(&cat, "Alpha Film"), film(&cat, "Beta Film"));
    let stop = AtomicBool::new(false);
    let writes = std::thread::scope(|s| {
        let devices: Vec<_> = (0..3)
            .map(|_| {
                s.spawn(|| {
                    let c = pa_library::rusqlite::Connection::open(&db).unwrap();
                    c.busy_timeout(Duration::from_secs(5)).unwrap();
                    let mut n = 0u32;
                    while !stop.load(Ordering::Relaxed) {
                        c.execute("UPDATE works SET title = title", []).unwrap();
                        n += 1;
                    }
                    n
                })
            })
            .collect();
        cat.delete_items(&[alpha], true).unwrap();
        stop.store(true, Ordering::Relaxed);
        devices.into_iter().map(|d| d.join().unwrap()).sum::<u32>()
    });
    assert!(writes > 0);
    assert_eq!(movie_titles(&cat), ["Beta Film"]);

    let other = pa_library::rusqlite::Connection::open(&db).unwrap();
    other.execute_batch("BEGIN IMMEDIATE").unwrap();
    std::thread::scope(|s| {
        let delete = s.spawn(|| cat.delete_items(&[beta], true));
        std::thread::sleep(Duration::from_secs(6));
        other.execute_batch("ROLLBACK").unwrap();
        delete.join().unwrap().unwrap();
    });
    assert!(movie_titles(&cat).is_empty());
    assert!(!root.join("Movies").exists());
}

/// BUG-126: the file is gone already (deleted from another device): the
/// library forgets the item instead of failing.
#[test]
fn files_that_are_gone_already_are_forgotten() {
    let (_dir, cat, root, _db) = two_films();
    let (alpha, beta) = (film(&cat, "Alpha Film"), film(&cat, "Beta Film"));
    std::fs::remove_dir_all(root.join("Movies/Alpha Film (2001)")).unwrap();
    std::fs::remove_file(root.join("Movies/Beta Film 2002.mkv")).unwrap();
    assert_eq!(cat.plan_delete(&[alpha]).unwrap()[0].plan.entries.len(), 0);
    cat.delete_items(&[alpha], false).unwrap();
    assert_eq!(movie_titles(&cat), ["Beta Film"]);
    cat.delete_items(&[beta], true).unwrap();
    assert!(movie_titles(&cat).is_empty());
}

/// A share that, like SMB, refuses to delete or move a file somebody has
/// open.
#[derive(Debug, Clone)]
struct Locking {
    fs: Arc<LocalFs>,
    open: Arc<Mutex<Vec<VfsPath>>>,
}

#[derive(Debug)]
struct LockedFile {
    file: Box<dyn ByteSource>,
    path: VfsPath,
    open: Arc<Mutex<Vec<VfsPath>>>,
}

impl Drop for LockedFile {
    fn drop(&mut self) {
        let mut open = self.open.lock().unwrap();
        let i = open.iter().position(|p| *p == self.path).unwrap();
        open.swap_remove(i);
    }
}

impl ByteSource for LockedFile {
    fn size(&self) -> u64 {
        self.file.size()
    }
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        self.file.read_at(offset, buf)
    }
}

impl Locking {
    fn check(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        let below = format!("{path}/");
        let open = self.open.lock().unwrap();
        if open
            .iter()
            .any(|p| p == path || p.as_str().starts_with(&below))
        {
            return Err(VfsError::new(ErrorKind::InUse, path.as_str()));
        }
        Ok(())
    }
}

impl Vfs for Locking {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        self.fs.list(dir)
    }
    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        self.fs.stat(path)
    }
    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        let file = self.fs.open(path)?;
        self.open.lock().unwrap().push(path.clone());
        Ok(Box::new(LockedFile {
            file,
            path: path.clone(),
            open: Arc::clone(&self.open),
        }))
    }
    fn as_write(&self) -> Option<&dyn VfsWrite> {
        Some(self)
    }
}

impl VfsWrite for Locking {
    fn create_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.fs.create_dir(path)
    }
    fn write_file(
        &self,
        path: &VfsPath,
        offset: u64,
        data: &mut dyn std::io::Read,
        len: u64,
    ) -> pa_vfs::Result<u64> {
        self.fs.write_file(path, offset, data, len)
    }
    fn rename(&self, from: &VfsPath, to: &VfsPath) -> pa_vfs::Result<()> {
        self.check(from)?;
        self.fs.rename(from, to)
    }
    fn remove_file(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.check(path)?;
        self.fs.remove_file(path)
    }
    fn remove_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.check(path)?;
        self.fs.remove_dir(path)
    }
    fn is_symlink(&self, path: &VfsPath) -> pa_vfs::Result<bool> {
        self.fs.is_symlink(path)
    }
}

impl Connector for Locking {
    fn connect(&self, _: &Source) -> Result<Arc<dyn Vfs>, Error> {
        Ok(Arc::new(self.clone()))
    }
}

/// [`two_films`] on a [`Locking`] share: the opener of an app and the files
/// open now.
fn locking() -> (tempfile::TempDir, Arc<Catalog>, Locking) {
    let (dir, cat, root, _db) = two_films();
    let share = Locking {
        fs: Arc::new(LocalFs::new(&root).unwrap()),
        open: Arc::default(),
    };
    cat.set_connector(Arc::new(share.clone()));
    (dir, Arc::new(cat), share)
}

const ALPHA: &str = "/Movies/Alpha Film (2001)/Alpha Film (2001).mkv";
const BETA: &str = "/Movies/Beta Film 2002.mkv";

/// BUG-204: the app closes its own files (a player still open, trickplay,
/// the files kept for the next range) and the delete goes through; its
/// readers get an error, and the file is not opened again meanwhile.
#[test]
fn a_delete_closes_the_files_of_the_app_itself() {
    let (_dir, cat, share) = locking();
    let opener = SourceOpener::new(Arc::clone(&cat));
    let source = cat.sources().unwrap()[0].id;
    let (alpha, beta) = (film(&cat, "Alpha Film"), film(&cat, "Beta Film"));
    let path = |p: &str| VfsPath::parse(p).unwrap();
    let player = opener.open_file(source, &path(ALPHA)).unwrap();
    let previews = opener.open_own(source, &path(ALPHA)).unwrap();
    let other = opener.open_file(source, &path(BETA)).unwrap();
    assert_eq!(share.open.lock().unwrap().len(), 3);

    // The film is in a folder of its own: the plan names the folder.
    opener.delete_items(&[alpha], false).unwrap();
    let mut buf = [0u8; 16];
    for f in [&player, &previews] {
        assert_eq!(
            f.read_at(0, &mut buf).unwrap_err().kind(),
            ErrorKind::NotFound
        );
    }
    assert_eq!(other.read_at(0, &mut buf).unwrap(), 16);
    assert_eq!(movie_titles(&cat), ["Beta Film"]);

    let closed = opener.close_files(source, &[path(BETA)]);
    assert!(share.open.lock().unwrap().is_empty());
    assert!(opener.open_file(source, &path(BETA)).is_err());
    drop(closed);
    drop(opener.open_file(source, &path(BETA)).unwrap());
    opener.delete_items(&[beta], true).unwrap();
    assert!(movie_titles(&cat).is_empty());
}

/// BUG-204: a file another program holds is "in use", not an unreachable
/// source, and the library keeps the film. When it is let go while the
/// delete tries again, the delete goes through.
#[test]
fn a_file_open_elsewhere_is_in_use() {
    let (_dir, cat, share) = locking();
    let opener = SourceOpener::new(Arc::clone(&cat));
    let beta = film(&cat, "Beta Film");
    let torrent = share.open(&VfsPath::parse(BETA).unwrap()).unwrap();
    let e = opener.delete_items(&[beta], true).unwrap_err();
    assert_eq!(e.code(), "file_in_use", "{e}");
    assert_eq!(movie_titles(&cat), ["Alpha Film", "Beta Film"]);

    std::thread::scope(|s| {
        let delete = s.spawn(|| opener.delete_items(&[beta], true));
        std::thread::sleep(Duration::from_millis(1500));
        drop(torrent);
        delete.join().unwrap().unwrap();
    });
    assert_eq!(movie_titles(&cat), ["Alpha Film"]);
}

/// BUG-204: after the player closed, the app does not keep the file open;
/// while somebody holds it, it stays open.
#[test]
fn a_file_nobody_reads_is_closed() {
    let (_dir, cat, share) = locking();
    let opener = SourceOpener::new(Arc::clone(&cat)).with_idle(Duration::from_millis(200));
    let source = cat.sources().unwrap()[0].id;
    let path = VfsPath::parse(BETA).unwrap();
    let count = || share.open.lock().unwrap().len();
    let player = opener.open_file(source, &path).unwrap();
    std::thread::sleep(Duration::from_millis(700));
    assert_eq!(count(), 1, "still in the player");
    drop(player);
    // The next range request finds the same open file.
    drop(opener.open_file(source, &path).unwrap());
    assert_eq!(count(), 1);
    for round in 0..2 {
        let started = Instant::now();
        while count() > 0 {
            assert!(started.elapsed() < Duration::from_secs(5), "round {round}");
            std::thread::sleep(Duration::from_millis(20));
        }
        // Opened again later: closed again.
        drop(opener.open_file(source, &path).unwrap());
    }
}

/// The user's own server as the app sees it: it answers a deletion with
/// `says` (SRV-030), or lists nothing once its session `ended`.
#[derive(Debug, Clone)]
struct OwnServer {
    fs: Arc<LocalFs>,
    says: Result<DeletionAnswer, ErrorKind>,
    ended: bool,
}

impl Vfs for OwnServer {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        self.fs.list(dir)
    }
    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        if self.ended {
            return Err(VfsError::new(ErrorKind::AuthenticationFailed, "ended"));
        }
        self.fs.stat(path)
    }
    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        self.fs.open(path)
    }
    fn as_media_deleter(&self) -> Option<&dyn MediaDeleter> {
        Some(self)
    }
}

impl MediaDeleter for OwnServer {
    fn plan(&self, _: &[VfsPath]) -> pa_vfs::Result<DeletionAnswer> {
        self.says.clone().map_err(|k| VfsError::new(k, "refused"))
    }
    fn delete(&self, _: &[VfsPath], _: bool) -> pa_vfs::Result<()> {
        panic!("it refused the plan")
    }
}

impl Connector for OwnServer {
    fn connect(&self, _: &Source) -> Result<Arc<dyn Vfs>, Error> {
        Ok(Arc::new(self.clone()))
    }
}

/// BUG-904: why the server keeps its files reaches the app, and nothing goes.
#[test]
fn the_reason_of_a_server_that_keeps_its_files() {
    let (_dir, cat, root, _db) = two_films();
    let alpha = film(&cat, "Alpha Film");
    let answer = |says, ended| {
        cat.set_connector(Arc::new(OwnServer {
            fs: Arc::new(LocalFs::new(&root).unwrap()),
            says,
            ended,
        }));
        assert!(cat.delete_items(&[alpha], true).is_err());
        cat.plan_delete(&[alpha]).unwrap_err()
    };
    let refused = |says| answer(says, false);
    let e = refused(Ok(DeletionAnswer::Off));
    assert!(matches!(e, Error::DeleteOff), "{e}");
    assert_eq!(e.code(), "delete_off");
    for named in [Some("/media/Films".to_owned()), None] {
        let e = refused(Ok(DeletionAnswer::ReadOnly {
            folder: named.clone(),
        }));
        assert_eq!(e.code(), "read_only");
        assert!(
            matches!(&e, Error::ReadOnly { folder } if *folder == named),
            "{e:?}"
        );
    }
    // Not the owner, or the session ended after the listing: the owner has
    // to sign in.
    for kind in [ErrorKind::PermissionDenied, ErrorKind::AuthenticationFailed] {
        let e = refused(Err(kind));
        assert!(matches!(e, Error::Denied(_)), "{kind:?}: {e}");
    }
    // It ended before: nothing is listed, and the owner does not help.
    let e = answer(Ok(DeletionAnswer::Off), true);
    assert_eq!(e.code(), "signed_out", "{e}");
    assert!(root.join("Movies/Alpha Film (2001)").is_dir());
    assert_eq!(movie_titles(&cat), ["Alpha Film", "Beta Film"]);
}

/// An own server whose listing is as old as the last `look_again`.
struct Remembers {
    root: std::path::PathBuf,
    seen: Mutex<std::collections::BTreeSet<String>>,
    off: std::sync::atomic::AtomicBool,
}

impl std::fmt::Debug for Remembers {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Remembers")
    }
}

impl Remembers {
    fn of(root: &std::path::Path) -> Self {
        let new = Self {
            root: root.to_path_buf(),
            seen: Mutex::default(),
            off: false.into(),
        };
        new.look_again();
        new
    }
}

impl Vfs for Remembers {
    fn look_again(&self) {
        let fs = LocalFs::new(&self.root).unwrap();
        let mut seen = std::collections::BTreeSet::new();
        let mut left = vec![VfsPath::root()];
        while let Some(dir) = left.pop() {
            for e in fs.list(&dir).unwrap() {
                seen.insert(e.path.as_str().to_owned());
                if e.metadata.kind == pa_vfs::EntryKind::Dir {
                    left.push(e.path);
                }
            }
        }
        *self.seen.lock().unwrap() = seen;
    }
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        let mut all = LocalFs::new(&self.root)?.list(dir)?;
        all.retain(|e| self.seen.lock().unwrap().contains(e.path.as_str()));
        Ok(all)
    }
    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        if self.off.load(std::sync::atomic::Ordering::Relaxed) {
            return Err(VfsError::new(ErrorKind::Unavailable, "off"));
        }
        if !self.seen.lock().unwrap().contains(path.as_str()) {
            return Err(VfsError::new(ErrorKind::NotFound, "gone"));
        }
        // Seen a moment ago, whether it is still there or not.
        Ok(Metadata {
            kind: pa_vfs::EntryKind::File,
            size: 1,
            modified_ms: None,
        })
    }
    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        LocalFs::new(&self.root)?.open(path)
    }
}

#[derive(Debug)]
struct Same(Arc<Remembers>);

impl Connector for Same {
    fn connect(&self, _: &Source) -> Result<Arc<dyn Vfs>, Error> {
        Ok(self.0.clone())
    }
}

/// BUG-905: a film another device deleted at the server is gone at once,
/// though the server was listed a moment ago and the library is busy.
#[test]
fn what_went_at_the_server_is_forgotten_at_once() {
    let (_dir, cat, root, db) = two_films();
    let source = cat.sources().unwrap()[0].id;
    pa_library::open(&db)
        .unwrap()
        .execute(
            "UPDATE sources SET kind = 'kinolune' WHERE id = ?1",
            [source],
        )
        .unwrap();
    let server = Arc::new(Remembers::of(&root));
    cat.set_connector(Arc::new(Same(Arc::clone(&server))));
    assert_eq!(cat.forget_gone(source).unwrap(), 0);

    std::fs::remove_dir_all(root.join("Movies/Alpha Film (2001)")).unwrap();
    server.off.store(true, std::sync::atomic::Ordering::Relaxed);
    assert!(cat.forget_gone(source).is_err());
    assert_eq!(movie_titles(&cat), ["Alpha Film", "Beta Film"], "it is off");

    server
        .off
        .store(false, std::sync::atomic::Ordering::Relaxed);
    assert_eq!(cat.forget_gone(source).unwrap(), 1);
    assert_eq!(movie_titles(&cat), ["Beta Film"]);

    // All of it at once: a scan decides, it may have moved.
    std::fs::remove_dir_all(root.join("Movies")).unwrap();
    std::fs::create_dir(root.join("Movies")).unwrap();
    let left = cat.forget_gone(source).unwrap();
    assert_eq!(left, 1, "the last film may go");
}
