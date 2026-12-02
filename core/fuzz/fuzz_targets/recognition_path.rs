// SPDX-License-Identifier: MPL-2.0
//! File and folder names from any share: the filename parser (META-005).
#![no_main]

use libfuzzer_sys::fuzz_target;
use pa_recognition::parse::{ParseOptions, folder_work, parse, parse_with};

fuzz_target!(|data: &[u8]| {
    let Ok(path) = std::str::from_utf8(data) else {
        return;
    };
    let result = parse(path);
    let _ = result.best();
    let _ = parse_with(
        path,
        &ParseOptions {
            max_hypotheses: 8,
            use_folders: false,
        },
    );
    let _ = folder_work(path);
});
