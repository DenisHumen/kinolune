// SPDX-License-Identifier: MPL-2.0
//! macOS: the discs the system mounted.
//!
//! The mount table is the kernel's own memory (`MNT_NOWAIT`): asking it
//! touches no drive. Discs are the volumes with a file system of discs; a
//! mounted disc image counts as one too.

use std::ffi::CStr;
use std::path::PathBuf;
use std::sync::Arc;

use pa_vfs::{LocalFs, Result};

use crate::{Content, Loaded, Volume};

/// A DVD and a Blu-ray, a CD with files, an audio CD.
const DISC_FILE_SYSTEMS: [&str; 3] = ["udf", "cd9660", AUDIO];
const AUDIO: &str = "cddafs";

fn text(field: &[libc::c_char]) -> String {
    // SAFETY: the kernel ends the names of a `statfs` with a NUL.
    unsafe { CStr::from_ptr(field.as_ptr()) }
        .to_string_lossy()
        .into_owned()
}

fn mounted() -> Vec<libc::statfs> {
    // SAFETY: a null buffer asks for the number of file systems.
    let count = unsafe { libc::getfsstat(std::ptr::null_mut(), 0, libc::MNT_NOWAIT) };
    // One may have been mounted meanwhile.
    let room = usize::try_from(count).unwrap_or(0) + 4;
    let mut all: Vec<libc::statfs> = Vec::with_capacity(room);
    let bytes = room * size_of::<libc::statfs>();
    // SAFETY: the buffer has room for `bytes`; the kernel says how many
    // entries it filled.
    unsafe {
        let n = libc::getfsstat(
            all.as_mut_ptr(),
            libc::c_int::try_from(bytes).unwrap_or(0),
            libc::MNT_NOWAIT,
        );
        all.set_len(usize::try_from(n).unwrap_or(0).min(room));
    }
    all
}

fn discs() -> Vec<(Loaded, String)> {
    mounted()
        .iter()
        .filter_map(|fs| {
            let kind = text(&fs.f_fstypename);
            DISC_FILE_SYSTEMS.contains(&kind.as_str()).then(|| {
                // `/dev/disk4`: another number for every disc put in.
                let device = text(&fs.f_mntfromname);
                let digits: String = device.chars().filter(char::is_ascii_digit).collect();
                let loaded = Loaded {
                    drive: text(&fs.f_mntonname),
                    change: digits.parse().unwrap_or(0),
                };
                (loaded, kind)
            })
        })
        .collect()
}

pub(super) fn loaded() -> Vec<Loaded> {
    discs().into_iter().map(|(l, _)| l).collect()
}

pub(super) fn open(loaded: &Loaded) -> Result<Volume> {
    let audio = discs().iter().any(|(l, kind)| l == loaded && kind == AUDIO);
    let folder = PathBuf::from(&loaded.drive);
    let name = folder
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    Ok(Volume {
        name,
        content: if audio {
            Content::Audio
        } else {
            Content::Files(Arc::new(LocalFs::new(&folder)?))
        },
    })
}
