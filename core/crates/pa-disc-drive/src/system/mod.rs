// SPDX-License-Identifier: MPL-2.0
//! The drives of the system this runs on.

#[cfg(target_os = "linux")]
mod linux;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(windows)]
mod windows;

#[cfg(target_os = "linux")]
use linux as imp;
#[cfg(target_os = "macos")]
use macos as imp;
#[cfg(windows)]
use windows as imp;

use pa_vfs::Result;

use crate::{DiscDrives, Loaded, Volume};

/// The optical drives of this computer; none on phones and TVs.
#[derive(Debug, Clone, Copy, Default)]
pub struct SystemDrives;

impl SystemDrives {
    /// The drives of this computer.
    #[must_use]
    pub fn new() -> Self {
        Self
    }
}

impl DiscDrives for SystemDrives {
    fn loaded(&self) -> Vec<Loaded> {
        let mut found = imp::loaded();
        found.sort();
        found
    }

    fn open(&self, loaded: &Loaded) -> Result<Volume> {
        let volume = imp::open(loaded)?;
        tracing::info!(target: "pa_disc_drive", drive = %loaded.drive, "a disc was read");
        Ok(volume)
    }
}

#[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
mod imp {
    use pa_vfs::{ErrorKind, Result, VfsError};

    use crate::{Loaded, Volume};

    pub(super) fn loaded() -> Vec<Loaded> {
        Vec::new()
    }

    pub(super) fn open(_: &Loaded) -> Result<Volume> {
        Err(VfsError::new(ErrorKind::Unsupported, "no drives here"))
    }
}
