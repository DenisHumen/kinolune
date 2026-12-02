// SPDX-License-Identifier: MPL-2.0
//! M3U/M3U8 playlists and .strm files from an HTTP link (NET-018).
#![no_main]

use libfuzzer_sys::fuzz_target;
use pa_vfs_http::{is_strm, parse_m3u, parse_strm};
use url::Url;

fuzz_target!(|data: &[u8]| {
    let Ok(text) = std::str::from_utf8(data) else {
        return;
    };
    let base = Url::parse("http://media.example/lists/movies.m3u").expect("base");
    if let Ok(list) = parse_m3u(text, Some(&base)) {
        for entry in &list.entries {
            let _ = entry.is_live();
        }
    }
    let _ = parse_m3u(text, None);
    let _ = parse_strm(text);
    let _ = is_strm(text);
});
