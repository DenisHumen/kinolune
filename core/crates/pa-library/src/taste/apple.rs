// SPDX-License-Identifier: MPL-2.0
//! iCloud and Time Machine leave the folder of the taste out
//! (docs/design/recommendations.md §2): the same mark as
//! `URLResourceValues.isExcludedFromBackup`, through the C functions of
//! `CoreFoundation`. In the core, so that iPhone, iPad, Mac and Apple TV
//! have it before the first line is written.

use std::ffi::c_void;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

type Ref = *const c_void;

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    static kCFURLIsExcludedFromBackupKey: Ref;
    static kCFBooleanTrue: Ref;
    fn CFURLCreateFromFileSystemRepresentation(
        allocator: Ref,
        buffer: *const u8,
        length: isize,
        is_directory: u8,
    ) -> Ref;
    fn CFURLSetResourcePropertyForKey(url: Ref, key: Ref, value: Ref, error: *mut Ref) -> u8;
    fn CFRelease(object: Ref);
}

/// Marks `dir`, which exists. `false`: the system refused.
pub(super) fn keep_out_of_backups(dir: &Path) -> bool {
    let path = dir.as_os_str().as_bytes();
    let Ok(length) = isize::try_from(path.len()) else {
        return false;
    };
    // SAFETY: `path` lives through the call and `length` is its length; a
    // null allocator is the default one. The URL is checked and released
    // once. The two constants are read only. No error is asked for.
    unsafe {
        let url =
            CFURLCreateFromFileSystemRepresentation(std::ptr::null(), path.as_ptr(), length, 1);
        if url.is_null() {
            return false;
        }
        let done = CFURLSetResourcePropertyForKey(
            url,
            kCFURLIsExcludedFromBackupKey,
            kCFBooleanTrue,
            std::ptr::null_mut(),
        );
        CFRelease(url);
        done != 0
    }
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use super::*;

    #[test]
    fn the_folder_is_marked() {
        let dir = std::env::temp_dir().join(format!("pa-taste-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert!(keep_out_of_backups(&dir));
        let marked = std::process::Command::new("tmutil")
            .arg("isexcluded")
            .arg(&dir)
            .output()
            .unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
        let said = String::from_utf8_lossy(&marked.stdout).into_owned();
        assert!(said.contains("[Excluded]"), "{said}");
    }
}
