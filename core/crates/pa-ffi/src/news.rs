// SPDX-License-Identifier: MPL-2.0
//! The own server says at once that films came or went (SRV-028); the phone
//! and the computer hear it through the change watcher, the Apple TV app,
//! which reads its sources itself, through this (BUG-905).

use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

use pa_catalog as c;

use crate::library::{CoreLibraryBrowser, LibraryBrowseError};

/// Called on a core thread: return fast.
#[uniffi::export(with_foreign)]
pub trait ServerNewsListener: Send + Sync {
    /// The server of `source_id` has something new. `opened`: it said
    /// nothing, the line to it is open now and something may have been missed
    /// before.
    fn on_news(&self, source_id: i64, opened: bool);
}

/// What a look at a source found.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct SourceChange {
    /// New or changed files: their titles and posters are still to come.
    pub found: bool,
    /// Files that are no longer there left the library.
    pub gone: bool,
}

/// The servers somebody listens to, by source; the flag ends the thread.
/// Nobody waits for one: it may be in the middle of connecting.
#[derive(Default)]
pub(crate) struct Lines(Mutex<BTreeMap<i64, Arc<AtomicBool>>>);

impl Lines {
    /// Keeps the lines of `wanted` and ends the others; returns what is to be
    /// opened.
    fn keep(&self, wanted: Vec<i64>) -> Vec<(i64, Arc<AtomicBool>)> {
        let mut open = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        open.retain(|id, stop| {
            let stays = wanted.contains(id);
            if !stays {
                stop.store(true, Ordering::Relaxed);
            }
            stays
        });
        let mut new = Vec::new();
        for id in wanted {
            if open.contains_key(&id) {
                continue;
            }
            let stop = Arc::new(AtomicBool::new(false));
            open.insert(id, Arc::clone(&stop));
            new.push((id, stop));
        }
        new
    }
}

impl Drop for Lines {
    fn drop(&mut self) {
        self.keep(Vec::new());
    }
}

#[uniffi::export]
impl CoreLibraryBrowser {
    /// Listens to the own servers among the sources until
    /// [`leave_servers`](Self::leave_servers). Call it again when sources
    /// came or went: the lines that are open stay.
    pub fn listen_to_servers(
        &self,
        listener: Arc<dyn ServerNewsListener>,
    ) -> Result<(), LibraryBrowseError> {
        let servers: Vec<c::Source> = self
            .catalog
            .all_sources()?
            .into_iter()
            .filter(|s| s.kind == "kinolune" && s.auto_scan)
            .collect();
        for (id, stop) in self.lines.keep(servers.iter().map(|s| s.id).collect()) {
            let Some(source) = servers.iter().find(|s| s.id == id).cloned() else {
                continue;
            };
            let catalog = Arc::clone(&self.catalog);
            let listener = Arc::clone(&listener);
            std::thread::spawn(move || {
                c::follow_source(&catalog, &source, &stop, &|heard| {
                    if !stop.load(Ordering::Relaxed) {
                        listener.on_news(source.id, heard != c::Heard::Library);
                    }
                });
            });
        }
        Ok(())
    }

    /// What was deleted at the own server of `source_id` leaves the library,
    /// also while [`fill_library`](Self::fill_library) goes on. `true`:
    /// something left. Blocks on the network for one listing.
    pub fn forget_gone(&self, source_id: i64) -> Result<bool, LibraryBrowseError> {
        Ok(self.catalog.forget_gone(source_id)? > 0)
    }

    /// Lists the files of one source anew, without titles and posters. Waits
    /// for a scan or for the titles that are fetched now, which may take
    /// minutes, and blocks on the network.
    pub fn refresh_source(&self, source_id: i64) -> Result<SourceChange, LibraryBrowseError> {
        let report = self.catalog.rescan_folders(
            source_id,
            &[pa_vfs::VfsPath::root()],
            &c::CancelToken::new(),
        )?;
        Ok(SourceChange {
            found: report.added + report.changed + report.restored > 0,
            gone: report.removed > 0,
        })
    }

    /// The app leaves the screen.
    pub fn leave_servers(&self) {
        self.lines.keep(Vec::new());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn open_lines_stay_and_others_end() {
        let lines = Lines::default();
        let first = lines.keep(vec![1, 2]);
        assert_eq!(first.iter().map(|(id, _)| *id).collect::<Vec<_>>(), [1, 2]);
        let more = lines.keep(vec![2, 3]);
        assert_eq!(more.iter().map(|(id, _)| *id).collect::<Vec<_>>(), [3]);
        assert!(first[0].1.load(Ordering::Relaxed), "the source is gone");
        assert!(!first[1].1.load(Ordering::Relaxed), "this line stays");
        drop(lines);
        assert!(first[1].1.load(Ordering::Relaxed));
        assert!(more[0].1.load(Ordering::Relaxed));
    }
}
