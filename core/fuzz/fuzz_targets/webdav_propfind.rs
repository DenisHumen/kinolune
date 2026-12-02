// SPDX-License-Identifier: MPL-2.0
//! WebDAV `207 Multi-Status` replies to PROPFIND (NET-004).
#![no_main]

use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let _ = pa_vfs_webdav::fuzzing::parse_propfind(data);
});
