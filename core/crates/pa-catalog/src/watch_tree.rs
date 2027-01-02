// SPDX-License-Identifier: MPL-2.0
//! The OS watch of a folder and everything in it, for [`crate::watch`].
//!
//! inotify (Linux, Android) watches one folder at a time. `notify` walks the
//! tree itself, but gives all of it up at the first folder it may not read,
//! such as the trash of another person (BUG-897). So the walk is made here:
//! hidden folders and folders that may not be read are left out, as the scan
//! leaves them out. FSEvents and Windows watch a tree as one.

use std::collections::{HashSet, VecDeque};
use std::path::{Path, PathBuf};

use notify::event::{EventKind, ModifyKind};
use notify::{RecommendedWatcher, RecursiveMode, Watcher};

/// Whether every folder needs a watch of its own.
const BY_FOLDER: bool = cfg!(any(target_os = "linux", target_os = "android"));

pub(crate) struct TreeWatcher {
    watcher: RecommendedWatcher,
    /// Folders that could not be read, until their rights change.
    denied: HashSet<PathBuf>,
}

impl TreeWatcher {
    pub(crate) fn new(on_event: impl notify::EventHandler) -> notify::Result<Self> {
        Ok(Self {
            watcher: notify::recommended_watcher(on_event)?,
            denied: HashSet::new(),
        })
    }

    /// Watches `root` and everything in it that the scan can see. An error
    /// means that `root` itself or the whole system (the limit of watches)
    /// does not allow it.
    pub(crate) fn watch(&mut self, root: &Path) -> notify::Result<()> {
        if !BY_FOLDER {
            return self.watcher.watch(root, RecursiveMode::Recursive);
        }
        let mut seen = HashSet::new();
        let mut folders = VecDeque::from([root.to_owned()]);
        while let Some(folder) = folders.pop_front() {
            // A link may lead back into the tree.
            if let Ok(real) = std::fs::canonicalize(&folder)
                && !seen.insert(real)
            {
                continue;
            }
            match self.watcher.watch(&folder, RecursiveMode::NonRecursive) {
                Ok(()) => {}
                Err(e) if folder != root && unreadable(&e) => {
                    self.denied.insert(folder);
                    continue;
                }
                // Gone meanwhile.
                Err(_) if folder != root && !folder.exists() => continue,
                Err(e) => return Err(e),
            }
            for entry in std::fs::read_dir(&folder).into_iter().flatten().flatten() {
                if entry.file_name().as_encoded_bytes().starts_with(b".") {
                    continue;
                }
                match entry.file_type() {
                    // Folders before links: an event has the path of its watch.
                    Ok(t) if t.is_dir() => folders.push_front(entry.path()),
                    Ok(t) if t.is_symlink() && entry.path().is_dir() => {
                        folders.push_back(entry.path());
                    }
                    _ => {}
                }
            }
        }
        Ok(())
    }

    /// Watches the folders that `event` brought or opened for reading, if
    /// they are `wanted`. What is in them already is found by the rescan of
    /// the folder they came into.
    pub(crate) fn follow(&mut self, event: &notify::Event, wanted: impl Fn(&Path) -> bool) {
        if !BY_FOLDER {
            return;
        }
        let came = matches!(
            event.kind,
            EventKind::Create(_) | EventKind::Modify(ModifyKind::Name(_))
        );
        for path in &event.paths {
            if (self.denied.remove(path) || came)
                && path.is_dir()
                && wanted(path)
                && let Err(e) = self.watch(path)
            {
                if unreadable(&e) {
                    self.denied.insert(path.clone());
                } else {
                    tracing::warn!(target: "pa_catalog::watch", error = %e, "a new folder is not watched");
                }
            }
        }
    }
}

fn unreadable(e: &notify::Error) -> bool {
    matches!(&e.kind, notify::ErrorKind::Io(e) if e.kind() == std::io::ErrorKind::PermissionDenied)
}
