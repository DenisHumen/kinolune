// SPDX-License-Identifier: MPL-2.0
//! The welcome program of Kinolune OS Desktop (DIST-061): thanks, what the computer is for,
//! which programs to install, and their installation. See README.md.

pub mod backend;
pub mod catalogue;
pub mod demo;
#[cfg(feature = "flatpak")]
pub mod flatpak;
pub mod look;
pub mod model;
pub mod moon;
pub mod saved;
pub mod text;
pub mod ui;
