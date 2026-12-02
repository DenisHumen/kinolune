// SPDX-License-Identifier: MPL-2.0
//! Sidecar .lrc/.txt lyrics in any encoding (MUS-012): BOM, UTF-16, CP1251.
#![no_main]

use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let _ = pa_lyrics::decode_text(data);
});
