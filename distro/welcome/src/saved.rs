// SPDX-License-Identifier: MPL-2.0
//! What is remembered between starts: the answers, what is left to install, and whether the
//! person is done with the program. It lives in the state folder of the user.

use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::{self, Write as _};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::catalogue::Purpose;

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Saved {
    /// "Finish" or "Not now" was pressed: no more start with the desktop.
    pub finished: bool,
    pub purposes: Vec<Purpose>,
    /// Ticks the person changed by hand.
    pub ticks: BTreeMap<String, bool>,
    /// Chosen and not installed yet: an installation that was cut short.
    pub pending: Vec<String>,
}

impl Saved {
    /// Nothing to ask at the next login. An installation that was cut short is asked about even
    /// when it was started later from the menu.
    pub fn over(&self) -> bool {
        self.finished && self.pending.is_empty()
    }
}

/// Where the state is kept; `None` keeps it in memory only (demo and tests).
#[derive(Clone, Debug, Default)]
pub struct Store(pub Option<PathBuf>);

impl Store {
    pub fn of_user() -> Self {
        let env = |name| {
            std::env::var_os(name)
                .map(PathBuf::from)
                .filter(|p| p.is_absolute())
        };
        Self(
            env("XDG_STATE_HOME")
                .or_else(|| env("HOME").map(|h| h.join(".local/state")))
                .map(|d| d.join("kinolune-welcome/state.json")),
        )
    }

    /// A missing or damaged file means a new start, never an error.
    pub fn load(&self) -> Saved {
        let Some(path) = &self.0 else {
            return Saved::default();
        };
        let Ok(text) = fs::read_to_string(path) else {
            return Saved::default();
        };
        serde_json::from_str(&text).unwrap_or_else(|e| {
            eprintln!(
                "kinolune-welcome: {} is damaged, starting over: {e}",
                path.display()
            );
            Saved::default()
        })
    }

    pub fn save(&self, saved: &Saved) {
        if let Some(path) = &self.0
            && let Err(e) = write(path, saved)
        {
            eprintln!("kinolune-welcome: cannot write {}: {e}", path.display());
        }
    }
}

/// Whole or not at all, also when the power goes out in the middle.
fn write(path: &Path, saved: &Saved) -> io::Result<()> {
    let dir = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
    fs::create_dir_all(dir)?;
    let new = path.with_extension("new");
    let mut file = File::create(&new)?;
    file.write_all(&serde_json::to_vec_pretty(saved)?)?;
    file.sync_all()?;
    fs::rename(&new, path)?;
    File::open(dir)?.sync_all()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store(name: &str) -> Store {
        let dir =
            std::env::temp_dir().join(format!("kinolune-welcome-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        Store(Some(dir.join("a/state.json")))
    }

    #[test]
    fn comes_back_as_it_was() {
        let store = store("back");
        assert_eq!(store.load(), Saved::default());
        let saved = Saved {
            purposes: vec![Purpose::Games],
            ticks: BTreeMap::from([("a.b.c".to_owned(), false)]),
            pending: vec!["d.e.f".to_owned()],
            ..Default::default()
        };
        store.save(&saved);
        assert_eq!(store.load(), saved);
    }

    #[test]
    fn a_damaged_file_is_a_new_start() {
        let store = store("damaged");
        store.save(&Saved {
            finished: true,
            ..Default::default()
        });
        fs::write(store.0.as_ref().unwrap(), "{\"finished\": tr").unwrap();
        assert_eq!(store.load(), Saved::default());
    }
}
