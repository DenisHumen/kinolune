// SPDX-License-Identifier: MPL-2.0
//! The write contract (NET-023) against `LocalFs`, plus local-only checks:
//! links are never followed by a delete, read-only folders and backends.

mod common;

use common::TempDir;
use pa_vfs::files::{self, Conflict};
use pa_vfs::write_contract::{self as wc, Generated};
use pa_vfs::{
    ByteSource, DirEntry, ErrorKind, LocalFs, Metadata, Result, Vfs, VfsError, VfsPath, VfsWrite,
    media_delete,
};

fn source() -> (TempDir, LocalFs) {
    let dir = TempDir::new();
    let vfs = LocalFs::new(dir.path()).expect("LocalFs::new");
    (dir, vfs)
}

macro_rules! case {
    ($($name:ident),+ $(,)?) => {$(
        #[test]
        fn $name() {
            let (_dir, vfs) = source();
            wc::$name(&vfs, &VfsPath::root());
        }
    )+};
}

case!(
    writable,
    folders,
    upload_conflicts,
    upload_cancel,
    move_and_rename,
    copy,
    trash,
    delete,
    delete_media
);

#[test]
fn run_all_nested_base() {
    let (dir, vfs) = source();
    std::fs::create_dir_all(dir.path().join("media/личное")).expect("mkdir");
    wc::run_all(&vfs, &VfsPath::parse("/media/личное").expect("path"), true);
}

/// BUG-136: the probe folder of another device (or one left by another
/// account) cannot be removed here; the source is still writable for us.
#[test]
fn a_probe_of_another_device_does_not_make_the_source_read_only() {
    let (dir, vfs) = source();
    let theirs = dir.path().join(".kinolune-write-probe");
    std::fs::create_dir_all(theirs.join("busy")).expect("mkdir");
    assert!(files::writability(&vfs).expect("probe"));
    let left: Vec<_> = std::fs::read_dir(dir.path())
        .expect("read_dir")
        .map(|e| e.expect("entry").path())
        .collect();
    assert_eq!(left, [theirs], "our own probe is gone");
}

#[test]
fn resume_64_mib() {
    let (_dir, vfs) = source();
    let r = wc::upload_resume(&vfs, &VfsPath::root(), 64 * 1024 * 1024 + 3, true);
    assert_eq!(r.part_after_break, 32 * 1024 * 1024 + 1);
    assert_eq!(r.sent_on_resume, 32 * 1024 * 1024 + 2);
}

/// The 1 GiB upload of the NET-023 "done when", on the local disk.
/// Ignored by default (writes 1 GiB); the live-server run includes it.
#[test]
#[ignore = "writes 1 GiB to the temp dir"]
fn resume_1_gib() {
    let (_dir, vfs) = source();
    let r = wc::upload_resume(&vfs, &VfsPath::root(), 1 << 30, true);
    assert_eq!(r.part_after_break, 1 << 29);
}

#[test]
fn between_two_local_sources() {
    let (_a, src) = source();
    let (_b, dst) = source();
    wc::between(&src, &VfsPath::root(), &dst, &VfsPath::root());
}

/// A stale `.part` of another file is not resumed.
/// BUG-176: a cancelled copy leaves nothing on the target, and the entry it
/// was replacing is back.
#[test]
fn a_cancelled_copy_leaves_nothing_behind() {
    let (a, src) = source();
    let (b, dst) = source();
    let film = a.path().join("Film (1940)");
    std::fs::create_dir_all(&film).expect("mkdir");
    std::fs::write(film.join("a.nfo"), b"small").expect("write");
    std::fs::write(film.join("film.mkv"), vec![7u8; 8 << 20]).expect("write");
    let from = VfsPath::parse("/Film (1940)").expect("path");
    let names = |dir: &std::path::Path| -> Vec<String> {
        std::fs::read_dir(dir)
            .expect("read_dir")
            .map(|e| e.expect("entry").file_name().into_string().expect("utf-8"))
            .filter(|n| n != files::TRASH_DIR)
            .collect()
    };
    // Stops in the middle of the big file.
    let mut stop = |done: u64, total: u64| total < 1 << 20 || done < 1 << 20;

    let root = VfsPath::root();
    let e = files::copy_between(&src, &from, &dst, &root, Conflict::KeepBoth, &mut stop)
        .expect_err("cancelled");
    assert_eq!(e.kind(), pa_vfs::ErrorKind::Cancelled);
    assert!(names(b.path()).is_empty(), "{:?}", names(b.path()));

    let old = b.path().join("Film (1940)");
    std::fs::create_dir_all(&old).expect("mkdir");
    std::fs::write(old.join("old.mkv"), b"the old one").expect("write");
    files::copy_between(&src, &from, &dst, &root, Conflict::Replace, &mut stop)
        .expect_err("cancelled");
    assert_eq!(names(b.path()), ["Film (1940)"]);
    assert_eq!(names(&old), ["old.mkv"]);
    assert!(film.join("film.mkv").exists(), "the original stays");
}

/// BUG-454: a cancel pressed when the last bytes are already on their way
/// still leaves nothing on the target.
#[test]
fn a_cancel_at_the_very_end_counts() {
    let (a, src) = source();
    let (b, dst) = source();
    std::fs::write(a.path().join("a.bin"), vec![7u8; 1 << 20]).expect("write");
    let from = VfsPath::parse("/a.bin").expect("path");
    let mut ends = 0;
    let e = files::copy_between(
        &src,
        &from,
        &dst,
        &VfsPath::root(),
        Conflict::KeepBoth,
        &mut |done, total| {
            ends += u32::from(done == total);
            ends < 2
        },
    )
    .expect_err("cancelled");
    assert_eq!(e.kind(), ErrorKind::Cancelled);
    let left = std::fs::read_dir(b.path()).expect("read_dir").count();
    assert_eq!(left, 0);
}

/// BUG-454: a copy into the folder of its original never replaces the
/// original with itself.
#[test]
fn a_copy_next_to_the_original_keeps_it() {
    let (dir, vfs) = source();
    std::fs::write(dir.path().join("a.bin"), b"data").expect("write");
    let out = files::copy_within(
        &vfs,
        &VfsPath::parse("/a.bin").expect("path"),
        &VfsPath::root(),
        Conflict::Replace,
        &mut |_, _| true,
    )
    .expect("copy");
    assert_eq!(out.path.as_str(), "/a (2).bin");
    for name in ["a.bin", "a (2).bin"] {
        assert_eq!(std::fs::read(dir.path().join(name)).expect(name), b"data");
    }
}

#[test]
fn foreign_part_is_not_resumed() {
    let (dir, vfs) = source();
    let other = Generated::new(4096, 1);
    let mut buf = vec![0u8; 4096];
    other.fill(0, &mut buf);
    std::fs::write(dir.path().join("a.bin.part"), &buf).expect("seed part");
    let data = Generated::new(10_000, 2);
    let mut d = data.clone();
    let mut first = None;
    let out = files::upload(
        &vfs,
        &VfsPath::root(),
        "a.bin",
        &mut d,
        Conflict::KeepBoth,
        &mut |done, _| {
            first.get_or_insert(done);
            true
        },
    )
    .expect("upload");
    assert_eq!(first, Some(0), "started over");
    wc::assert_same(&vfs, &out.path, &data);
}

#[cfg(unix)]
#[test]
fn delete_removes_links_not_targets() {
    let (dir, vfs) = source();
    let outside = TempDir::new();
    std::fs::write(outside.path().join("keep.txt"), b"keep").expect("write");
    std::fs::create_dir(dir.path().join("tree")).expect("mkdir");
    std::os::unix::fs::symlink(outside.path(), dir.path().join("tree/link-dir")).expect("link");
    std::os::unix::fs::symlink(
        outside.path().join("keep.txt"),
        dir.path().join("tree/link-file"),
    )
    .expect("link");
    files::delete_permanently(&vfs, &VfsPath::parse("/tree").expect("p")).expect("delete");
    assert!(!dir.path().join("tree").exists());
    assert_eq!(
        std::fs::read(outside.path().join("keep.txt")).expect("kept"),
        b"keep"
    );

    // The same through the trash and a purge.
    std::fs::create_dir(dir.path().join("tree2")).expect("mkdir");
    std::os::unix::fs::symlink(outside.path(), dir.path().join("tree2/link-dir")).expect("link");
    files::trash(&vfs, &VfsPath::parse("/tree2").expect("p")).expect("trash");
    files::empty_trash(&vfs).expect("empty");
    assert_eq!(
        std::fs::read(outside.path().join("keep.txt")).expect("kept"),
        b"keep"
    );
}

/// A folder the user may read but not write (skipped as root, which may
/// write anywhere).
#[cfg(unix)]
#[test]
fn read_only_folder() {
    use std::os::unix::fs::PermissionsExt;
    let (dir, _) = source();
    let ro = dir.path().join("ro");
    std::fs::create_dir(&ro).expect("mkdir");
    std::fs::write(ro.join("film.mkv"), b"x").expect("write");
    std::fs::set_permissions(&ro, std::fs::Permissions::from_mode(0o555)).expect("chmod");
    if std::fs::write(ro.join("probe"), b"").is_ok() {
        eprintln!("running as a user that ignores permissions; skipped");
        let _ = std::fs::set_permissions(&ro, std::fs::Permissions::from_mode(0o755));
        return;
    }
    let vfs = LocalFs::new(&ro).expect("LocalFs::new");
    wc::read_only(&vfs, &VfsPath::root());
    std::fs::set_permissions(&ro, std::fs::Permissions::from_mode(0o755)).expect("chmod back");
}

/// A backend without a write side is read-only, whatever the folder allows.
#[test]
fn backend_without_writes_is_read_only() {
    #[derive(Debug)]
    struct ReadOnly(LocalFs);
    impl Vfs for ReadOnly {
        fn list(&self, dir: &VfsPath) -> Result<Vec<DirEntry>> {
            self.0.list(dir)
        }
        fn stat(&self, path: &VfsPath) -> Result<Metadata> {
            self.0.stat(path)
        }
        fn open(&self, path: &VfsPath) -> Result<Box<dyn ByteSource>> {
            self.0.open(path)
        }
    }
    let (_dir, vfs) = source();
    wc::read_only(&ReadOnly(vfs), &VfsPath::root());
}

#[test]
fn writes_never_touch_the_root() {
    use pa_vfs::{ErrorKind, VfsWrite};
    let (_dir, vfs) = source();
    let root = VfsPath::root();
    for e in [
        vfs.create_dir(&root),
        vfs.remove_dir(&root),
        vfs.remove_file(&root),
        vfs.rename(&root, &VfsPath::parse("/x").expect("p")),
    ] {
        assert_eq!(e.expect_err("root").kind(), ErrorKind::InvalidPath);
    }
}

/// A source with another disk mounted at `/pool`: no rename goes in or out
/// of it, and no film may be copied.
#[derive(Debug)]
struct TwoDisks(LocalFs);

impl TwoDisks {
    fn on_pool(path: &VfsPath) -> bool {
        path.components().next() == Some("pool")
    }
}

impl Vfs for TwoDisks {
    fn list(&self, dir: &VfsPath) -> Result<Vec<DirEntry>> {
        self.0.list(dir)
    }
    fn stat(&self, path: &VfsPath) -> Result<Metadata> {
        self.0.stat(path)
    }
    fn open(&self, path: &VfsPath) -> Result<Box<dyn ByteSource>> {
        self.0.open(path)
    }
    fn as_write(&self) -> Option<&dyn VfsWrite> {
        Some(self)
    }
    fn mounts(&self) -> Vec<VfsPath> {
        vec![VfsPath::parse("/pool").expect("path")]
    }
}

impl VfsWrite for TwoDisks {
    fn create_dir(&self, path: &VfsPath) -> Result<()> {
        self.0.create_dir(path)
    }
    fn write_file(
        &self,
        path: &VfsPath,
        offset: u64,
        data: &mut dyn std::io::Read,
        len: u64,
    ) -> Result<u64> {
        assert_eq!(path.file_name(), Some(files::TRASH_ORIGIN), "copied");
        self.0.write_file(path, offset, data, len)
    }
    fn rename(&self, from: &VfsPath, to: &VfsPath) -> Result<()> {
        if Self::on_pool(from) != Self::on_pool(to) {
            return Err(VfsError::new(ErrorKind::Unsupported, "another disk"));
        }
        self.0.rename(from, to)
    }
    fn remove_file(&self, path: &VfsPath) -> Result<()> {
        self.0.remove_file(path)
    }
    fn remove_dir(&self, path: &VfsPath) -> Result<()> {
        assert_ne!(path.as_str(), "/pool", "a disk cannot be removed");
        self.0.remove_dir(path)
    }
    fn is_symlink(&self, path: &VfsPath) -> Result<bool> {
        self.0.is_symlink(path)
    }
}

/// SRV-030: a film on another disk of the library goes to the trash of that
/// disk, comes back and goes for good; nothing is copied between disks.
#[test]
fn every_disk_has_its_own_trash() {
    let (dir, local) = source();
    let vfs = TwoDisks(local);
    let p = |s: &str| VfsPath::parse(s).expect("path");
    std::fs::create_dir_all(dir.path().join("pool/Solaris")).expect("mkdir");
    for film in ["Alien.mkv", "pool/Stalker.mkv", "pool/Solaris/Solaris.mkv"] {
        std::fs::write(dir.path().join(film), film).expect("write");
    }
    for film in ["/Alien.mkv", "/pool/Solaris", "/pool/Stalker.mkv"] {
        files::trash(&vfs, &p(film)).expect("trash");
    }
    assert!(dir.path().join("pool").join(files::TRASH_DIR).is_dir());
    let items = files::list_trash(&vfs).expect("list");
    assert_eq!(items.len(), 3);
    let id = |film: &str| {
        let found = items.iter().find(|i| i.original == p(film));
        found.expect("in the trash").id.clone()
    };
    files::restore(&vfs, &id("/pool/Solaris"), Conflict::Skip).expect("restore");
    assert!(dir.path().join("pool/Solaris/Solaris.mkv").exists());
    files::delete_from_trash(&vfs, &id("/pool/Stalker.mkv")).expect("delete");
    let gone = files::delete_from_trash(&vfs, &id("/pool/Stalker.mkv"));
    assert_eq!(gone.expect_err("gone").kind(), ErrorKind::NotFound);
    assert_eq!(files::empty_trash(&vfs).expect("empty"), 1);

    // The last film of a disk: its folder goes, the disk stays.
    let film = [p("/pool/Solaris/Solaris.mkv")];
    std::fs::remove_dir_all(dir.path().join("pool").join(files::TRASH_DIR)).expect("rm");
    let plan = media_delete::plan(&vfs, &film, &VfsPath::root()).expect("plan");
    let paths: Vec<_> = plan.entries.iter().map(|e| e.path.as_str()).collect();
    assert_eq!(paths, ["/pool/Solaris"]);
}

/// A folder of films as Android gives it to an app: any folder, but only
/// files that are films by their extension.
#[derive(Debug)]
struct FilmsOnly(LocalFs);

impl Vfs for FilmsOnly {
    fn list(&self, dir: &VfsPath) -> Result<Vec<DirEntry>> {
        self.0.list(dir)
    }
    fn stat(&self, path: &VfsPath) -> Result<Metadata> {
        self.0.stat(path)
    }
    fn open(&self, path: &VfsPath) -> Result<Box<dyn ByteSource>> {
        self.0.open(path)
    }
    fn as_write(&self) -> Option<&dyn VfsWrite> {
        Some(self)
    }
}

impl VfsWrite for FilmsOnly {
    fn create_dir(&self, path: &VfsPath) -> Result<()> {
        self.0.create_dir(path)
    }
    fn write_file(
        &self,
        path: &VfsPath,
        offset: u64,
        data: &mut dyn std::io::Read,
        len: u64,
    ) -> Result<u64> {
        if !path.as_str().ends_with(".mkv") {
            return Err(VfsError::new(ErrorKind::PermissionDenied, "not a film"));
        }
        self.0.write_file(path, offset, data, len)
    }
    fn rename(&self, from: &VfsPath, to: &VfsPath) -> Result<()> {
        self.0.rename(from, to)
    }
    fn part_name(&self, name: &str) -> String {
        files::typed_part_name(name)
    }
    fn remove_file(&self, path: &VfsPath) -> Result<()> {
        self.0.remove_file(path)
    }
    fn remove_dir(&self, path: &VfsPath) -> Result<()> {
        self.0.remove_dir(path)
    }
}

/// BUG-643: films are copied into such a folder, go to its trash and come
/// back to where they were.
#[test]
fn a_folder_that_takes_only_films() {
    let p = |s: &str| VfsPath::parse(s).expect("path");
    let (from, src) = source();
    std::fs::create_dir(from.path().join("Solaris (1972)")).expect("mkdir");
    std::fs::write(from.path().join("Solaris (1972)/Solaris.mkv"), "film").expect("write");
    let (dir, local) = source();
    let vfs = FilmsOnly(local);
    let out = files::copy_between(
        &src,
        &p("/Solaris (1972)"),
        &vfs,
        &VfsPath::root(),
        Conflict::KeepBoth,
        &mut |_, _| true,
    );
    out.expect("copy");
    let film = dir.path().join("Solaris (1972)/Solaris.mkv");
    assert_eq!(std::fs::read(&film).expect("read"), b"film");
    assert_eq!(vfs.list(&p("/Solaris (1972)")).expect("list").len(), 1);

    for path in ["/Solaris (1972)/Solaris.mkv", "/Solaris (1972)"] {
        files::trash(&vfs, &p(path)).expect("trash");
        assert!(!dir.path().join(&path[1..]).exists());
        let items = files::list_trash(&vfs).expect("list");
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].original, p(path));
        files::restore(&vfs, &items[0].id, Conflict::Skip).expect("restore");
        assert_eq!(std::fs::read(&film).expect("read"), b"film");
        assert!(files::list_trash(&vfs).expect("list").is_empty());
    }
}
