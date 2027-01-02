// SPDX-License-Identifier: MPL-2.0
//! Linux: the drives the kernel's cdrom driver knows.
//!
//! A desktop mounts a disc by itself and it is read there. A server, and a
//! desktop that mounts nothing, reads the same files from the device through
//! [`IsoFs`]: that needs only the right to read `/dev/sr0` (group `cdrom`,
//! or `--device /dev/sr0` for a container), no mount and no root.

use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{FileExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use pa_vfs::iso::IsoFs;
use pa_vfs::{ByteSource, LocalFs, Result, VfsError};

use crate::{Content, Loaded, Volume};

// <linux/cdrom.h>
const CDROM_DRIVE_STATUS: u32 = 0x5326;
const CDROM_DISC_STATUS: u32 = 0x5327;
const CDSL_CURRENT: libc::c_int = libc::c_int::MAX;
const CDS_DISC_OK: libc::c_int = 4;
const CDS_AUDIO: libc::c_int = 100;

/// `drive name:` of `/proc/sys/dev/cdrom/info`: `sr1`, `sr0`.
fn drive_names(info: &str) -> Vec<String> {
    info.lines()
        .find_map(|l| l.strip_prefix("drive name:"))
        .map(|names| names.split_whitespace().map(str::to_owned).collect())
        .unwrap_or_default()
}

/// A file of `/proc/sys` in one read: the cdrom driver gives its text to the
/// first read and nothing to the next ones, and `fs::read_to_string` begins
/// with a small one.
fn in_one_read(mut file: impl Read) -> String {
    let mut text = [0; 4096];
    let n = file.read(&mut text).unwrap_or(0);
    String::from_utf8_lossy(&text[..n]).into_owned()
}

/// Where `device` is mounted, by the text of `/proc/self/mountinfo`.
fn mount_point(table: &str, device: &str) -> Option<PathBuf> {
    table.lines().find_map(|line| {
        let (own, rest) = line.split_once(" - ")?;
        let (source, root) = (rest.split(' ').nth(1)?, own.split(' ').nth(3)?);
        (source == device && root == "/").then(|| unescape(own.split(' ').nth(4)?))?
    })
}

/// The kernel writes a space in a mount point as `\040`.
fn unescape(s: &str) -> Option<PathBuf> {
    use std::os::unix::ffi::OsStringExt;
    let mut out = Vec::with_capacity(s.len());
    let mut bytes = s.as_bytes();
    while let Some((&b, rest)) = bytes.split_first() {
        if b == b'\\' {
            let octal = std::str::from_utf8(rest.get(..3)?).ok()?;
            out.push(u8::from_str_radix(octal, 8).ok()?);
            bytes = &rest[3..];
        } else {
            out.push(b);
            bytes = rest;
        }
    }
    Some(std::ffi::OsString::from_vec(out).into())
}

/// `O_NONBLOCK`: opens an empty drive too, does not pull its tray in, and
/// leaves the button of the drive working while the disc is read.
fn handle(device: &str) -> std::io::Result<File> {
    fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK)
        .open(device)
}

fn ask(device: &File, request: u32, arg: libc::c_int) -> libc::c_int {
    // SAFETY: both requests take a number and give a number; the handle is
    // open. The type of a request differs between C libraries.
    unsafe { libc::ioctl(device.as_raw_fd(), request as _, arg) }
}

/// Counts the discs of a drive since the start of the system (Linux 5.15);
/// without it the size of the disc tells one from another.
fn change(name: &str) -> u64 {
    ["diskseq", "size"]
        .iter()
        .find_map(|f| {
            fs::read_to_string(format!("/sys/block/{name}/{f}"))
                .ok()?
                .trim()
                .parse()
                .ok()
        })
        .unwrap_or(0)
}

fn mounts() -> String {
    fs::read_to_string("/proc/self/mountinfo").unwrap_or_default()
}

pub(super) fn loaded() -> Vec<Loaded> {
    let info = File::open("/proc/sys/dev/cdrom/info").map_or_else(|_| String::new(), in_one_read);
    let names = drive_names(&info);
    if names.is_empty() {
        return Vec::new();
    }
    let mounts = mounts();
    names
        .into_iter()
        .filter_map(|name| {
            let drive = format!("/dev/{name}");
            // In a sandbox the device may be out of sight, the mounted disc
            // is not.
            let there = mount_point(&mounts, &drive).is_some()
                || handle(&drive)
                    .is_ok_and(|d| ask(&d, CDROM_DRIVE_STATUS, CDSL_CURRENT) == CDS_DISC_OK);
            there.then(|| Loaded {
                change: change(&name),
                drive,
            })
        })
        .collect()
}

pub(super) fn open(loaded: &Loaded) -> Result<Volume> {
    let device = handle(&loaded.drive);
    if let Ok(d) = &device
        && ask(d, CDROM_DISC_STATUS, 0) == CDS_AUDIO
    {
        return Ok(Volume {
            name: String::new(),
            content: Content::Audio,
        });
    }
    let disc = Device::open(&loaded.drive).and_then(|d| IsoFs::open(Arc::new(d)));
    if let Some(folder) = mount_point(&mounts(), &loaded.drive) {
        return Ok(Volume {
            // The name of the folder may have been changed to be unique.
            name: disc.map_or_else(|_| folder_name(&folder), |d| d.volume_id().to_owned()),
            content: Content::Files(Arc::new(LocalFs::new(&folder)?)),
        });
    }
    let disc = disc?;
    Ok(Volume {
        name: disc.volume_id().to_owned(),
        content: Content::Files(Arc::new(disc)),
    })
}

fn folder_name(folder: &Path) -> String {
    folder
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// The bytes of a disc.
#[derive(Debug)]
struct Device {
    file: File,
    size: u64,
}

impl Device {
    fn open(device: &str) -> Result<Self> {
        let failed = |e| VfsError::from_io(e, "disc");
        let mut file = handle(device).map_err(failed)?;
        // A device has no length of its own in its metadata.
        let size = file.seek(SeekFrom::End(0)).map_err(failed)?;
        Ok(Self { file, size })
    }
}

impl ByteSource for Device {
    fn size(&self) -> u64 {
        self.size
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> Result<usize> {
        if offset >= self.size || buf.is_empty() {
            return Ok(0);
        }
        loop {
            match self.file.read_at(buf, offset) {
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                r => return r.map_err(|e| VfsError::from_io(e, "disc")),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn drives_of_the_kernel() {
        let info = "CD-ROM information, Id: cdrom.c 3.20 2003/12/17\n\n\
                    drive name:\t\tsr1\tsr0\ndrive speed:\t\t48\t24\n";
        assert_eq!(drive_names(info), ["sr1", "sr0"]);
        assert!(drive_names("").is_empty());
        assert!(drive_names("drive name:\n").is_empty());
    }

    #[test]
    fn the_list_of_drives_is_whole() {
        // As the kernel does it: everything to the first read, then nothing.
        struct Kernel<'a>(&'a [u8]);
        impl Read for Kernel<'_> {
            fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
                let n = self.0.len().min(buf.len());
                buf[..n].copy_from_slice(&self.0[..n]);
                self.0 = &[];
                Ok(n)
            }
        }
        let info = "CD-ROM information, Id: cdrom.c 3.20 2003/12/17\n\ndrive name:\t\tsr0\n";
        assert_eq!(in_one_read(Kernel(info.as_bytes())), info);
        // The real one, where the cdrom driver is loaded.
        if let Ok(file) = File::open("/proc/sys/dev/cdrom/info") {
            assert!(in_one_read(file).contains("\ndrive name:"));
        }
    }

    #[test]
    fn the_mount_point_of_a_disc() {
        let table = "\
22 1 0:21 / / rw,relatime shared:1 - ext4 /dev/sda1 rw
90 22 11:0 / /run/media/me/MY\\040MOVIE ro,nosuid shared:5 - udf /dev/sr0 ro
91 22 11:1 /part /mnt/part ro - iso9660 /dev/sr1 ro
";
        assert_eq!(
            mount_point(table, "/dev/sr0"),
            Some(PathBuf::from("/run/media/me/MY MOVIE"))
        );
        assert_eq!(mount_point(table, "/dev/sr1"), None);
        assert_eq!(mount_point(table, "/dev/sr"), None);
    }

    #[test]
    fn a_disc_is_read_from_its_device() {
        use pa_vfs::iso::build::{ImageBuilder, Layout};
        use pa_vfs::{Vfs, VfsPath};
        // A file stands in for the device: it is read the same way.
        let image = ImageBuilder::new(Layout::BluRay, "MY_MOVIE")
            .file("BDMV/index.bdmv", b"INDX0200".to_vec())
            .build();
        let file = tempfile::NamedTempFile::new().unwrap();
        fs::write(file.path(), image).unwrap();
        let device = Device::open(file.path().to_str().unwrap()).unwrap();
        let disc = IsoFs::open(Arc::new(device)).unwrap();
        assert_eq!(disc.volume_id(), "MY_MOVIE");
        let index = VfsPath::parse("/BDMV/index.bdmv").unwrap();
        assert_eq!(disc.stat(&index).unwrap().size, 8);
    }
}
