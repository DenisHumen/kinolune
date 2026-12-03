// SPDX-License-Identifier: MPL-2.0
//! The parts of an HLS or direct-play link (SRV-017): the signed token and
//! the part name. A forged token never passes; a part has one name only.
#![no_main]

use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let Ok(text) = std::str::from_utf8(data) else {
        return;
    };
    let (token, part) = text.split_once('/').unwrap_or((text, text));
    pa_server::fuzzing::hls_part(part);
    pa_server::fuzzing::stream_token(token, part);
});
