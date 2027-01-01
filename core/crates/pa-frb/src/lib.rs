// SPDX-License-Identifier: MPL-2.0
//! flutter_rust_bridge facade of the project_alpha core (ADR-0001).
//!
//! Dart reaches the core through the package `clients/flutter/packages/pa_core`.
//! The public API lives in [`api`]: every domain is its own module
//! `src/api/<domain>.rs`, adding a domain means one `pub mod` line in
//! `src/api/mod.rs`. Swift and Kotlin use `pa-ffi` (UniFFI) instead; both
//! facades call the same core crates, so the answers match.
//!
//! `src/frb_generated.rs` is produced by `flutter_rust_bridge_codegen generate`
//! (`just core frb`); do not edit it by hand.

pub mod api;
mod app_lock;
mod bus;
mod dsd_streams;
mod exclusive_rates;
pub mod music_engine;
mod shared;
mod skip_queue;
mod streams;
mod threads;
mod uri_source;
// Generated and formatted by the codegen; `cargo fmt` would reorder imports.
#[rustfmt::skip]
mod frb_generated;

/// The desktop notice agent (SRV-023): the runners of Linux (and later
/// Windows and macOS) call it for `<app> --notice-agent --data-dir <dir>`
/// before Flutter starts, so the agent runs without the engine. Returns
/// the process exit code.
#[unsafe(no_mangle)]
pub extern "C" fn kinolune_notice_agent_main() -> i32 {
    pa_server_notice::agent::main()
}
