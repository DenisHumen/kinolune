// SPDX-License-Identifier: MPL-2.0
//! Windows: drive letters of type CD-ROM.

use std::ffi::c_void;
use std::path::PathBuf;
use std::ptr::{null, null_mut};
use std::sync::Arc;

use pa_vfs::{LocalFs, Result, Vfs, VfsError, VfsPath};

use crate::{Content, Loaded, Volume, only_audio_tracks};

const DRIVE_CDROM: u32 = 5;
const FILE_READ_ATTRIBUTES: u32 = 0x80;
const FILE_SHARE_READ_WRITE: u32 = 3;
const OPEN_EXISTING: u32 = 3;
const INVALID_HANDLE: isize = -1;
/// Is there a disc, and how often was it changed. Meant for a handle opened
/// with `FILE_READ_ATTRIBUTES`: no file system is mounted for it.
const IOCTL_STORAGE_CHECK_VERIFY2: u32 = 0x002D_0800;
/// No message box of the system about an empty drive.
const SEM_FAILCRITICALERRORS: u32 = 1;

#[link(name = "kernel32")]
unsafe extern "system" {
    fn GetLogicalDrives() -> u32;
    fn GetDriveTypeW(root: *const u16) -> u32;
    fn SetThreadErrorMode(mode: u32, old: *mut u32) -> i32;
    fn CreateFileW(
        name: *const u16,
        access: u32,
        share: u32,
        security: *const c_void,
        disposition: u32,
        flags: u32,
        template: isize,
    ) -> isize;
    fn DeviceIoControl(
        device: isize,
        code: u32,
        input: *const c_void,
        input_len: u32,
        output: *mut c_void,
        output_len: u32,
        returned: *mut u32,
        overlapped: *mut c_void,
    ) -> i32;
    fn CloseHandle(handle: isize) -> i32;
    fn GetVolumeInformationW(
        root: *const u16,
        name: *mut u16,
        name_len: u32,
        serial: *mut u32,
        max_component: *mut u32,
        flags: *mut u32,
        file_system: *mut u16,
        file_system_len: u32,
    ) -> i32;
}

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}

/// How often the disc of `drive` (`D:`) was changed; `None`: no disc.
fn media(drive: &str) -> Option<u64> {
    let device = wide(&format!(r"\\.\{drive}"));
    // SAFETY: `device` is a NUL-terminated string that outlives the call.
    let handle = unsafe {
        CreateFileW(
            device.as_ptr(),
            FILE_READ_ATTRIBUTES,
            FILE_SHARE_READ_WRITE,
            null(),
            OPEN_EXISTING,
            0,
            0,
        )
    };
    if handle == INVALID_HANDLE {
        return None;
    }
    let mut count = 0u32;
    let mut returned = 0u32;
    // SAFETY: `handle` is open; the output buffer is one `u32`, as said.
    let ok = unsafe {
        DeviceIoControl(
            handle,
            IOCTL_STORAGE_CHECK_VERIFY2,
            null(),
            0,
            (&raw mut count).cast(),
            4,
            &raw mut returned,
            null_mut(),
        )
    };
    // SAFETY: opened above and not used after this.
    unsafe { CloseHandle(handle) };
    (ok != 0).then_some(u64::from(count))
}

pub(super) fn loaded() -> Vec<Loaded> {
    // SAFETY: no arguments.
    let letters = unsafe { GetLogicalDrives() };
    (b'A'..=b'Z')
        .enumerate()
        .filter(|(i, _)| letters >> i & 1 == 1)
        .map(|(_, l)| format!("{}:", char::from(l)))
        .filter(|drive| {
            let root = wide(&format!("{drive}\\"));
            // SAFETY: `root` is a NUL-terminated string.
            unsafe { GetDriveTypeW(root.as_ptr()) == DRIVE_CDROM }
        })
        .filter_map(|drive| {
            Some(Loaded {
                change: media(&drive)?,
                drive,
            })
        })
        .collect()
}

pub(super) fn open(loaded: &Loaded) -> Result<Volume> {
    let folder = PathBuf::from(format!("{}\\", loaded.drive));
    let root = wide(&format!("{}\\", loaded.drive));
    let mut name = [0u16; 261];
    // SAFETY: the strings are NUL-terminated, the length is the buffer's;
    // what is not wanted may be null.
    let ok = unsafe {
        SetThreadErrorMode(SEM_FAILCRITICALERRORS, null_mut());
        GetVolumeInformationW(
            root.as_ptr(),
            name.as_mut_ptr(),
            261,
            null_mut(),
            null_mut(),
            null_mut(),
            null_mut(),
            0,
        )
    };
    if ok == 0 {
        return Err(VfsError::from_io(
            std::io::Error::last_os_error(),
            &loaded.drive,
        ));
    }
    let end = name.iter().position(|c| *c == 0).unwrap_or(name.len());
    let fs = LocalFs::new(&folder)?;
    let top: Vec<String> = fs
        .list(&VfsPath::root())?
        .into_iter()
        .map(|e| e.name)
        .collect();
    Ok(Volume {
        name: String::from_utf16_lossy(&name[..end]).trim().to_owned(),
        content: if only_audio_tracks(&top) {
            Content::Audio
        } else {
            Content::Files(Arc::new(fs))
        },
    })
}
