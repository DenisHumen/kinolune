// SPDX-License-Identifier: MPL-2.0
//! What the small programs of Kinolune OS Desktop share (DIST-060).

use std::path::{Path, PathBuf};
use std::{env, fs, io};

/// Languages the system speaks. Everything else is English.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Lang {
    En,
    Ru,
    Uk,
}

impl Lang {
    /// By the rules of POSIX: the first of the three that is set and not empty.
    pub fn from_env() -> Self {
        let set = ["LC_ALL", "LC_MESSAGES", "LANG"]
            .iter()
            .find_map(|name| env::var(name).ok().filter(|v| !v.is_empty()));
        Self::from_locale(set.as_deref().unwrap_or(""))
    }

    pub fn from_locale(locale: &str) -> Self {
        match locale.split(['_', '.', '@']).next() {
            Some("ru") => Self::Ru,
            Some("uk") => Self::Uk,
            _ => Self::En,
        }
    }

    pub fn pick(self, en: &'static str, ru: &'static str, uk: &'static str) -> &'static str {
        match self {
            Self::En => en,
            Self::Ru => ru,
            Self::Uk => uk,
        }
    }
}

/// `$XDG_STATE_HOME`, or its place by default.
pub fn state_home() -> Option<PathBuf> {
    absolute("XDG_STATE_HOME").or_else(|| Some(absolute("HOME")?.join(".local/state")))
}

/// A folder from the environment; a relative path does not count (XDG base directories).
pub fn absolute(name: &str) -> Option<PathBuf> {
    env::var_os(name).map(PathBuf::from).filter(|p| p.is_absolute())
}

/// A whole file or the old one: a power cut leaves no half of it.
pub fn write_whole(path: &Path, text: &str) -> io::Result<()> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    let mut new = path.as_os_str().to_owned();
    new.push(".new");
    fs::write(&new, text)?;
    fs::File::open(&new)?.sync_all()?;
    fs::rename(&new, path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_language_comes_from_the_locale() {
        assert_eq!(Lang::from_locale("ru_RU.UTF-8"), Lang::Ru);
        assert_eq!(Lang::from_locale("uk"), Lang::Uk);
        assert_eq!(Lang::from_locale("C.UTF-8"), Lang::En);
        assert_eq!(Lang::from_locale("run_DI"), Lang::En);
        assert_eq!(Lang::from_locale(""), Lang::En);
    }
}
