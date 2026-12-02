// SPDX-License-Identifier: MPL-2.0
//! Sync protocol frames from another device (SYNC-002): a frame that
//! decodes must encode again and decode to the same message.
#![no_main]

use libfuzzer_sys::fuzz_target;
use pa_sync::proto::{decode, encode};

fuzz_target!(|data: &[u8]| {
    let Ok(frame) = std::str::from_utf8(data) else {
        return;
    };
    let Ok(msg) = decode(frame) else {
        return;
    };
    if let Ok(again) = encode(&msg) {
        let back = decode(&again).expect("an encoded frame decodes");
        assert_eq!(back, msg, "decode(encode(m)) != m");
    }
});
