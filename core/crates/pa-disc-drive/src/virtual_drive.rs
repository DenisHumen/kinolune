// SPDX-License-Identifier: MPL-2.0
//! A drive whose disc is a folder, for tests.

use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use pa_vfs::{ErrorKind, LocalFs, Result, VfsError};

use crate::{Content, DiscDrives, Loaded, Volume};

/// The disc in a [`VirtualDrive`].
#[derive(Debug, Clone)]
enum Disc {
    Folder { name: String, folder: PathBuf },
    Audio,
}

/// One drive; a disc is put in and taken out by calls.
#[derive(Debug, Default)]
pub struct VirtualDrive {
    /// The disc, and how many were put in so far.
    state: Mutex<(Option<Disc>, u64)>,
}

impl VirtualDrive {
    /// An empty drive.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    fn put(&self, disc: Option<Disc>) {
        let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if disc.is_some() {
            s.1 += 1;
        }
        s.0 = disc;
    }

    /// Puts in a disc called `name` with the files of `folder`.
    pub fn insert(&self, name: &str, folder: impl Into<PathBuf>) {
        self.put(Some(Disc::Folder {
            name: name.to_owned(),
            folder: folder.into(),
        }));
    }

    /// Puts in an audio CD.
    pub fn insert_audio(&self) {
        self.put(Some(Disc::Audio));
    }

    /// Takes the disc out.
    pub fn eject(&self) {
        self.put(None);
    }
}

impl DiscDrives for VirtualDrive {
    fn loaded(&self) -> Vec<Loaded> {
        let s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        s.0.iter()
            .map(|_| Loaded {
                drive: "virtual".to_owned(),
                change: s.1,
            })
            .collect()
    }

    fn open(&self, _loaded: &Loaded) -> Result<Volume> {
        let disc = self
            .state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .0
            .clone();
        match disc {
            Some(Disc::Folder { name, folder }) => Ok(Volume {
                name,
                content: Content::Files(Arc::new(LocalFs::new(&folder)?)),
            }),
            Some(Disc::Audio) => Ok(Volume {
                name: String::new(),
                content: Content::Audio,
            }),
            None => Err(VfsError::new(ErrorKind::NotFound, "no disc in the drive")),
        }
    }
}
