// SPDX-License-Identifier: MPL-2.0
//! Which new servers were already shown on this device.
//!
//! `server-notices.json` in the app's data directory, shared by the
//! desktop agent, the Android background check and the app's own notice:
//! `{"v":1,"seen":{"<server id>":<unix seconds>}}`. One server makes one
//! notification; entries older than [`KEEP`] are dropped, so a server that
//! is still not set up a month later is offered again.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

/// File name in the app's data directory.
pub const FILE: &str = "server-notices.json";

/// How long a shown server stays "seen".
pub const KEEP: Duration = Duration::from_secs(30 * 24 * 60 * 60);

#[derive(Debug, Default, Serialize, Deserialize)]
struct Data {
    #[serde(default = "version")]
    v: u32,
    #[serde(default)]
    seen: BTreeMap<String, u64>,
}

fn version() -> u32 {
    1
}

/// The "already shown" list, read from and written to its file.
#[derive(Debug)]
pub struct SeenStore {
    path: PathBuf,
}

impl SeenStore {
    /// The store in `data_dir`.
    pub fn in_dir(data_dir: &Path) -> Self {
        Self {
            path: data_dir.join(FILE),
        }
    }

    /// Path of the file.
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// True if server `id` was shown within [`KEEP`].
    pub fn is_seen(&self, id: &str) -> bool {
        self.is_seen_at(id, now())
    }

    fn is_seen_at(&self, id: &str, now: u64) -> bool {
        self.load()
            .seen
            .get(id)
            .is_some_and(|&at| now.saturating_sub(at) < KEEP.as_secs())
    }

    /// Records that server `id` was shown now (and drops old entries).
    pub fn mark(&self, id: &str) -> std::io::Result<()> {
        self.mark_at(id, now())
    }

    fn mark_at(&self, id: &str, now: u64) -> std::io::Result<()> {
        let mut data = self.load();
        data.v = version();
        data.seen
            .retain(|_, at| now.saturating_sub(*at) < KEEP.as_secs());
        data.seen.insert(id.to_owned(), now);
        let json = serde_json::to_vec(&data).map_err(std::io::Error::other)?;
        if let Some(dir) = self.path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        // Write then rename: readers never see half a file.
        let tmp = self.path.with_extension("json.tmp");
        std::fs::write(&tmp, json)?;
        std::fs::rename(&tmp, &self.path)
    }

    fn load(&self) -> Data {
        std::fs::read(&self.path)
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default()
    }
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn marks_survive_a_new_store_and_expire() {
        let dir = tempfile::tempdir().unwrap();
        let store = SeenStore::in_dir(dir.path());
        assert!(!store.is_seen("a"));
        store.mark_at("a", 1_000).unwrap();
        // Another process (the app, a restart of the agent) sees it.
        let again = SeenStore::in_dir(dir.path());
        assert!(again.is_seen_at("a", 1_000 + 60));
        assert!(!again.is_seen_at("b", 1_000));
        // A month later it is offered again, and dropped on the next write.
        let later = 1_000 + KEEP.as_secs();
        assert!(!again.is_seen_at("a", later));
        again.mark_at("b", later).unwrap();
        let text = std::fs::read_to_string(again.path()).unwrap();
        assert!(!text.contains("\"a\""), "{text}");
        assert!(text.contains("\"b\""), "{text}");
    }

    #[test]
    fn a_broken_file_is_an_empty_list() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join(FILE), "{not json").unwrap();
        let store = SeenStore::in_dir(dir.path());
        assert!(!store.is_seen("a"));
        store.mark("a").unwrap();
        assert!(store.is_seen("a"));
    }
}
