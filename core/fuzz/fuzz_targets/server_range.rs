// SPDX-License-Identifier: MPL-2.0
//! The `Range` header of file, stream and optimized-copy requests (SRV-017):
//! a served range always lies inside the file.
#![no_main]

use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let (size, header) = match data.split_first_chunk::<8>() {
        Some((size, rest)) => (u64::from_le_bytes(*size), rest),
        None => (0, data),
    };
    let Ok(header) = std::str::from_utf8(header) else {
        return;
    };
    for size in [size, size % 4096, 0, 1, u64::MAX] {
        pa_server::fuzzing::range(header, size);
        pa_server::fuzzing::range(&format!("bytes={header}"), size);
    }
});
