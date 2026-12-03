// SPDX-License-Identifier: MPL-2.0
//! `ffprobe` JSON of a library file (SRV-008/SRV-017): tags and stream
//! fields come from the file, the parser never panics on them.
#![no_main]

use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    pa_server::fuzzing::probe_json(data);
});
