// SPDX-License-Identifier: MPL-2.0
//! The `Vfs` trait and directory listing types.

use std::fmt;

use crate::error::Result;
use crate::path::VfsPath;
use crate::source::ByteSource;
use crate::write::VfsWrite;

/// Kind of a directory entry.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[non_exhaustive]
pub enum EntryKind {
    /// A regular file; can be opened.
    File,
    /// A directory; can be listed.
    Dir,
    /// Anything else: devices, sockets, broken links, entries the backend
    /// cannot classify. The scanner skips them.
    Other,
}

/// What `stat` and `list` report about an entry.
///
/// Symbolic links are followed: a link to a file is a [`EntryKind::File`]
/// with the target's size. A link whose target is missing is
/// [`EntryKind::Other`].
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct Metadata {
    /// File, directory or other.
    pub kind: EntryKind,
    /// Size in bytes for files; `0` for directories and other entries.
    pub size: u64,
    /// Last modification time, Unix milliseconds (as in `pa-model`);
    /// `None` if the backend does not report it.
    pub modified_ms: Option<i64>,
}

impl Metadata {
    /// `true` for [`EntryKind::File`].
    #[must_use]
    pub fn is_file(&self) -> bool {
        self.kind == EntryKind::File
    }

    /// `true` for [`EntryKind::Dir`].
    #[must_use]
    pub fn is_dir(&self) -> bool {
        self.kind == EntryKind::Dir
    }
}

/// One entry returned by [`Vfs::list`].
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct DirEntry {
    /// The entry name (last path component).
    pub name: String,
    /// Full path: the listed directory joined with `name`.
    pub path: VfsPath,
    /// Same data as [`Vfs::stat`] on `path`.
    pub metadata: Metadata,
}

/// A copy of a file that a source makes on request (SRV-012): a media
/// server transcodes a film into a small file for download.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum Variant {
    /// An MP4 at about this bit rate (video and audio), kbit/s.
    Optimized {
        /// `4000` or `8000` on a Kinolune server.
        bitrate_kbps: u32,
    },
}

/// Where a [`Variant`] stands.
#[derive(Debug, Clone, PartialEq)]
#[non_exhaustive]
pub enum Prepared {
    /// Ready: read it at this path of the same source.
    Ready(VfsPath),
    /// The source is making it; ask again later.
    Pending {
        /// 0.0..=1.0, when the source tells.
        progress: Option<f64>,
    },
}

/// A browsable media source: a local folder, an SMB share, an NFS export,
/// a WebDAV collection, an SFTP directory.
///
/// One `Vfs` value is bound to one source root (and one set of credentials);
/// every path is relative to that root. The trait is object-safe and the
/// methods are blocking (ADR-0013): the scanner and the source manager hold
/// `Arc<dyn Vfs>` and call it from worker threads.
///
/// Every backend must pass the shared [`contract`](crate::contract) suite.
pub trait Vfs: Send + Sync + fmt::Debug {
    /// Lists the direct children of `dir`, without `.` and `..`.
    ///
    /// The order is unspecified. Hidden and system files are returned as
    /// is: filtering is the scanner's job. Entries whose names the backend
    /// cannot represent as UTF-8 are skipped.
    ///
    /// Errors: [`NotFound`](crate::ErrorKind::NotFound),
    /// [`NotADirectory`](crate::ErrorKind::NotADirectory) when `dir` is a file.
    fn list(&self, dir: &VfsPath) -> Result<Vec<DirEntry>>;

    /// Metadata of one entry. The root `/` is always a directory.
    ///
    /// Errors: [`NotFound`](crate::ErrorKind::NotFound).
    fn stat(&self, path: &VfsPath) -> Result<Metadata>;

    /// Opens a file for positional reads.
    ///
    /// Errors: [`NotFound`](crate::ErrorKind::NotFound),
    /// [`IsADirectory`](crate::ErrorKind::IsADirectory) when `path` is a directory.
    fn open(&self, path: &VfsPath) -> Result<Box<dyn ByteSource>>;

    /// The write side of this source (NET-023), or `None` for a backend
    /// that only reads (media servers, NFS, archives).
    ///
    /// `Some` means the protocol can write, not that this share lets us:
    /// a read-only share is found by [`files::writability`](crate::files::writability).
    fn as_write(&self) -> Option<&dyn VfsWrite> {
        None
    }

    /// A source that is read-only for us and deletes its media itself when
    /// its owner asks (SRV-030): the user's own server.
    fn as_media_deleter(&self) -> Option<&dyn MediaDeleter> {
        None
    }

    /// A source that is read-only for us and takes new media when its owner
    /// sends them (SRV-037): the user's own server.
    fn as_media_receiver(&self) -> Option<&dyn MediaReceiver> {
        None
    }

    /// Folders of this source that are other disks (mounts), without those
    /// in hidden folders: nothing can be moved between them and the rest by
    /// a rename. Empty when there are none or it is not known.
    fn mounts(&self) -> Vec<VfsPath> {
        Vec::new()
    }

    /// Asks the source for `variant` of the file at `path` (SRV-012).
    /// With `start` the source starts making it (again, after a failure)
    /// unless it is there or being made; without, it only tells how far it
    /// got. Once it is [`Prepared::Ready`] it is read like any file of the
    /// source.
    ///
    /// Errors: [`Unsupported`](crate::ErrorKind::Unsupported) for sources
    /// that do not make variants (the default),
    /// [`NotFound`](crate::ErrorKind::NotFound), or the error that stopped
    /// the source making it.
    fn prepare(&self, path: &VfsPath, variant: Variant, start: bool) -> Result<Prepared> {
        let _ = (variant, start);
        Err(crate::VfsError::new(
            crate::ErrorKind::Unsupported,
            format!("{path}: this source does not make copies"),
        ))
    }

    /// How fast the source has been sending lately, kbit/s; `None` when it
    /// is not measured or nothing was read (SRV-031).
    fn link_kbps(&self) -> Option<u32> {
        None
    }

    /// Forgets the listings kept of the source, so that the next call sees
    /// it as it is now: a scan starts with this (BUG-451). Sources that
    /// remember nothing do nothing.
    fn look_again(&self) {}

    /// Whether this source keeps the hashes of its files and hands them over
    /// ([`known_oshash`](Self::known_oshash)): the user's own server
    /// (LIB-034).
    fn knows_hashes(&self) -> bool {
        false
    }

    /// The size and the OSHash of the file at `path` when the source knows
    /// them already. Reads nothing for it: `None` means "not known", not
    /// that there is no such file.
    fn known_oshash(&self, path: &VfsPath) -> Option<(u64, String)> {
        let _ = path;
        None
    }
}

/// What a source says to deleting some of its media ([`MediaDeleter::plan`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DeletionAnswer {
    /// It would delete this.
    Plan(crate::media_delete::DeletionPlan),
    /// Its owner switched deleting off.
    Off,
    /// It has no right to write where the files are (BUG-904).
    ReadOnly {
        /// That folder as the source names it, when it said so.
        folder: Option<String>,
    },
}

/// Deletes media at the source itself (SRV-030, [`Vfs::as_media_deleter`]).
pub trait MediaDeleter: Send + Sync {
    /// What deleting the media files `files` takes, with their satellites
    /// and the folders they leave empty, or why the source keeps its files.
    /// Changes nothing.
    ///
    /// Errors: [`PermissionDenied`](crate::ErrorKind::PermissionDenied) when
    /// the person signed in is not the owner of the source,
    /// [`Unsupported`](crate::ErrorKind::Unsupported) when the source is too
    /// old to delete.
    fn plan(&self, files: &[VfsPath]) -> Result<DeletionAnswer>;

    /// Deletes what [`plan`](Self::plan) tells: to the trash of the source,
    /// or for good with `permanent`.
    fn delete(&self, files: &[VfsPath], permanent: bool) -> Result<()>;
}

/// Takes media sent to the source (SRV-037, [`Vfs::as_media_receiver`]).
pub trait MediaReceiver: Send + Sync {
    /// Whether it would take a film from us now: the person signed in may,
    /// and the source can write.
    fn receives(&self) -> Result<bool>;

    /// Sends `data` as `name` into `dir`, whose folders need not be there.
    /// Goes on from what an earlier attempt left; a file of that name that
    /// is another one stays, and the new one gets a free name. Returns where
    /// it is.
    ///
    /// Errors: [`PermissionDenied`](crate::ErrorKind::PermissionDenied),
    /// [`StorageFull`](crate::ErrorKind::StorageFull),
    /// [`Cancelled`](crate::ErrorKind::Cancelled) when `on_progress` says so
    /// (what was sent is then deleted).
    fn receive(
        &self,
        dir: &VfsPath,
        name: &str,
        data: &mut dyn crate::files::UploadData,
        on_progress: crate::files::OnProgress<'_>,
    ) -> Result<VfsPath>;
}

impl<T: Vfs + ?Sized> Vfs for Box<T> {
    fn list(&self, dir: &VfsPath) -> Result<Vec<DirEntry>> {
        (**self).list(dir)
    }
    fn stat(&self, path: &VfsPath) -> Result<Metadata> {
        (**self).stat(path)
    }
    fn open(&self, path: &VfsPath) -> Result<Box<dyn ByteSource>> {
        (**self).open(path)
    }
    fn as_write(&self) -> Option<&dyn VfsWrite> {
        (**self).as_write()
    }
    fn as_media_deleter(&self) -> Option<&dyn MediaDeleter> {
        (**self).as_media_deleter()
    }
    fn as_media_receiver(&self) -> Option<&dyn MediaReceiver> {
        (**self).as_media_receiver()
    }
    fn mounts(&self) -> Vec<VfsPath> {
        (**self).mounts()
    }
    fn prepare(&self, path: &VfsPath, variant: Variant, start: bool) -> Result<Prepared> {
        (**self).prepare(path, variant, start)
    }
    fn link_kbps(&self) -> Option<u32> {
        (**self).link_kbps()
    }
    fn look_again(&self) {
        (**self).look_again();
    }
    fn knows_hashes(&self) -> bool {
        (**self).knows_hashes()
    }
    fn known_oshash(&self, path: &VfsPath) -> Option<(u64, String)> {
        (**self).known_oshash(path)
    }
}

impl<T: Vfs + ?Sized> Vfs for std::sync::Arc<T> {
    fn list(&self, dir: &VfsPath) -> Result<Vec<DirEntry>> {
        (**self).list(dir)
    }
    fn stat(&self, path: &VfsPath) -> Result<Metadata> {
        (**self).stat(path)
    }
    fn open(&self, path: &VfsPath) -> Result<Box<dyn ByteSource>> {
        (**self).open(path)
    }
    fn as_write(&self) -> Option<&dyn VfsWrite> {
        (**self).as_write()
    }
    fn as_media_deleter(&self) -> Option<&dyn MediaDeleter> {
        (**self).as_media_deleter()
    }
    fn as_media_receiver(&self) -> Option<&dyn MediaReceiver> {
        (**self).as_media_receiver()
    }
    fn mounts(&self) -> Vec<VfsPath> {
        (**self).mounts()
    }
    fn prepare(&self, path: &VfsPath, variant: Variant, start: bool) -> Result<Prepared> {
        (**self).prepare(path, variant, start)
    }
    fn link_kbps(&self) -> Option<u32> {
        (**self).link_kbps()
    }
    fn look_again(&self) {
        (**self).look_again();
    }
    fn knows_hashes(&self) -> bool {
        (**self).knows_hashes()
    }
    fn known_oshash(&self, path: &VfsPath) -> Option<(u64, String)> {
        (**self).known_oshash(path)
    }
}
