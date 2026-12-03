// SPDX-License-Identifier: MPL-2.0
//! The keyframe index (`Cues`) of a Matroska file in a library (remux,
//! SRV-010/SRV-017): any bytes give nothing or sorted keyframe times.
#![no_main]

use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    pa_server::fuzzing::matroska_cues(data);
});
