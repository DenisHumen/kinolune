// SPDX-License-Identifier: MPL-2.0
//! Discs in the optical drives of this computer (PLAY-020, ADR-0139).
//!
//! [`DiscDrives`] has two questions. [`loaded`](DiscDrives::loaded) — which
//! drives hold a disc — is asked every [`STEP`] and is answered by the drive
//! or the system from memory: it never reads the disc, so an idle drive goes
//! to sleep. [`open`](DiscDrives::open) reads the volume and is called once
//! per inserted disc. [`Watch`] asks the first and says when the answer
//! changes.
//!
//! - **Windows:** drive letters of type CD-ROM, `IOCTL_STORAGE_CHECK_VERIFY2`
//!   on a handle that mounts nothing; its counter changes with every disc.
//! - **Linux:** `/proc/sys/dev/cdrom/info`, `CDROM_DRIVE_STATUS` on a
//!   non-blocking handle (does not close the tray), the disk sequence number
//!   of the kernel. A mounted disc is read through its mount point; a server
//!   mounts nothing, there the disc is read from the device itself.
//! - **macOS:** the mount table the kernel keeps: the system mounts every
//!   readable disc by itself.
//! - **Elsewhere** (phones, TVs): no drives.
//!
//! Nothing here removes or gets around a copy protection: a protected disc is
//! only recognised as one, by the caller.

mod system;
mod virtual_drive;
mod watch;

use std::sync::Arc;
use std::time::Duration;

use pa_vfs::{Result, Vfs};

pub use system::SystemDrives;
pub use virtual_drive::VirtualDrive;
pub use watch::Watch;

/// How often the drives are asked.
pub const STEP: Duration = Duration::from_secs(2);

/// A drive with a disc in it.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Loaded {
    /// `D:`, `/dev/sr0`, `/Volumes/MY_MOVIE`.
    pub drive: String,
    /// Another number: another disc, or the same one put in again.
    pub change: u64,
}

/// What is on a disc.
#[derive(Debug, Clone)]
pub struct Volume {
    /// Name of the volume (`MY_MOVIE`); empty if it has none.
    pub name: String,
    pub content: Content,
}

/// What a disc holds.
#[derive(Debug, Clone)]
pub enum Content {
    /// Files.
    Files(Arc<dyn Vfs>),
    /// Music tracks and no files (an audio CD).
    Audio,
}

/// The optical drives; a trait, so tests put a folder into a drive
/// ([`VirtualDrive`]).
pub trait DiscDrives: Send + Sync {
    /// The drives with a disc, in a steady order. Must not read a disc.
    fn loaded(&self) -> Vec<Loaded>;

    /// Reads the volume of the disc in `loaded`.
    ///
    /// # Errors
    ///
    /// The disc cannot be read: it is blank or damaged, was taken out, or the
    /// system does not let this program read it.
    fn open(&self, loaded: &Loaded) -> Result<Volume>;
}

/// Whether the top of a volume holds only the tracks Windows shows for an
/// audio CD (`Track01.cda`).
#[cfg(any(windows, test))]
fn only_audio_tracks(names: &[String]) -> bool {
    !names.is_empty()
        && names.iter().all(|n| {
            n.rsplit_once('.')
                .is_some_and(|(_, e)| e.eq_ignore_ascii_case("cda"))
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_audio_cd_shows_only_tracks() {
        let names = |n: &[&str]| n.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        assert!(only_audio_tracks(&names(&["Track01.cda", "Track02.CDA"])));
        assert!(!only_audio_tracks(&names(&["Track01.cda", "VIDEO_TS"])));
        assert!(!only_audio_tracks(&[]));
    }

    /// Whatever this machine has, asking must not fail or hang.
    #[test]
    fn the_drives_of_this_machine_can_be_asked() {
        let drives = SystemDrives::new();
        let first = drives.loaded();
        assert_eq!(first, drives.loaded());
    }
}
