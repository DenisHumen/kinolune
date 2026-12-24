// SPDX-License-Identifier: MPL-2.0
//! The open dataset «file hash → ID» (META-022) for Dart: loading it from a
//! file, forgetting it, and the votes of this library for the user to send.
//! The calls are methods of [`CoreLibrary`]; see `pa_catalog::hash_dataset`.

use crate::api::library::{CoreLibrary, LibraryError};

type Result<T> = std::result::Result<T, LibraryError>;

/// The file with the votes of this library.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreHashExport {
    pub text: String,
    /// Files of the library in it; 0 — nothing to send.
    pub files: u32,
    /// Pairs that go out as votes: neither hash nor id can be read there.
    pub votes: u32,
    /// Pairs in the open: enough people have voted for them already.
    pub open: u32,
}

/// What loading a dataset did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CoreHashImport {
    /// Pairs in the dataset.
    pub records: u32,
    /// Files of the library the dataset decided.
    pub matched: u32,
}

fn n(v: usize) -> u32 {
    u32::try_from(v).unwrap_or(u32::MAX)
}

impl CoreLibrary {
    /// Votes for the matches the user confirmed. Makes the text only;
    /// nothing is sent anywhere.
    pub fn export_hash_votes(&self) -> Result<CoreHashExport> {
        let e = self.catalog().export_hash_votes()?;
        Ok(CoreHashExport {
            text: e.text,
            files: n(e.files),
            votes: n(e.votes),
            open: n(e.open),
        })
    }

    /// Replaces the loaded dataset with `bytes`, all or nothing, and looks
    /// the library up in it.
    pub fn import_hash_dataset(&self, bytes: Vec<u8>) -> Result<CoreHashImport> {
        let r = self.catalog().import_hash_dataset(&mut bytes.as_slice())?;
        Ok(CoreHashImport {
            records: n(r.records),
            matched: n(r.matched),
        })
    }

    /// Pairs in the loaded dataset; 0 — none is loaded.
    pub fn hash_dataset_len(&self) -> Result<u32> {
        Ok(n(self.catalog().hash_dataset_len()?))
    }

    /// Forgets the loaded dataset; what it recognised stays.
    pub fn clear_hash_dataset(&self) -> Result<()> {
        Ok(self.catalog().clear_hash_dataset()?)
    }
}
