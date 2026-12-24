// SPDX-License-Identifier: MPL-2.0
//! "New Kinolune server found — tap to set up" (SRV-023, ADR-0192).
//!
//! A fresh server without an owner announces TXT `setup=1` on mDNS
//! (SRV-021). This crate turns that into a notification on devices where
//! Kinolune is only installed:
//!
//! - [`watch::NewServerWatcher`] picks new, not yet set up servers out of
//!   the discovery events (the desktop agent and the media server use it);
//! - [`seen::SeenStore`] remembers which servers were already shown, so one
//!   server makes one notification (shared with the app and the Android
//!   check through `server-notices.json`);
//! - [`agent`] is the light desktop agent: the app's own executable started
//!   with `--notice-agent` at login, without Flutter (the runner calls
//!   [`agent::main`] through `pa-frb`);
//! - [`family`] finds the user's other devices this one is not joined with
//!   yet (BUG-072), for the same agent;
//! - [`link`] builds and parses `kinolune://setup?server=<id>`: the link
//!   carries only the id, the app finds the server on the LAN itself;
//! - [`relay`] is the push relay seam (Kinolune+, off): [`relay::PushRelay`]
//!   behind [`relay::RelayGate`], which asks `Entitlements` and the user's
//!   setting first.
//!
//! Everything except the relay stays inside the home network.

pub mod agent;
pub mod family;
pub mod launch;
pub mod link;
#[cfg(all(target_os = "linux", feature = "desktop"))]
pub mod linux;
pub mod program;
pub mod relay;
pub mod seen;
pub mod texts;
pub mod watch;

pub use link::{parse_setup_link, setup_link};
pub use seen::SeenStore;
pub use watch::{NewServer, NewServerWatcher};
