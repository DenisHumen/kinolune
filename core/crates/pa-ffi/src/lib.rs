// SPDX-License-Identifier: MPL-2.0
//! UniFFI facade of the project_alpha core.
//!
//! This crate is the only place where the core API is exported to Kotlin and
//! Swift (ADR-0001). Every domain lives in its own module `src/<domain>.rs`;
//! adding a domain means adding exactly one `mod` line below
//! (docs/ROADMAP.md §0.5).
//!
//! Bindings are generated, not committed: run `just core bindings`.

uniffi::setup_scaffolding!();

mod actions;
mod apple_engine;
mod away;
mod cloud_device;
#[cfg(test)]
mod cloud_fake;
mod discovery;
mod events;
mod family;
mod fill;
mod fix_match;
mod library;
mod media;
mod music;
mod news;
mod playback;
mod profiles;
mod runtime;
mod secrets;
mod streams;
mod twitch;
mod twitch_chat;
pub mod twitch_family;
mod version;

pub use actions::*;
pub use apple_engine::*;
pub use away::*;
pub use cloud_device::*;
pub use discovery::*;
pub use events::*;
pub use family::*;
pub use fill::*;
pub use library::*;
pub use media::*;
pub use music::*;
pub use news::*;
pub use playback::*;
pub use profiles::*;
pub use runtime::*;
pub use secrets::*;
pub use streams::*;
pub use twitch::*;
pub use twitch_chat::*;
pub use version::{build_capabilities, build_flavor, core_version};
