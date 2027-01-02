// SPDX-License-Identifier: MPL-2.0

//! What people chose. alpha-admin reads the folders from the same file
//! (distro/admin/internal/desktop) and makes libraries of them.

use crate::{Failure, Paths};
use serde::{Deserialize, Serialize};
use std::fs::{self, File};
use std::io::{ErrorKind, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Folder {
    /// Where it is, in the home of `owner`.
    pub path: PathBuf,
    /// What it is called in the Media share and in the library.
    pub name: String,
    pub owner: u32,
    /// As the media server has it: video or music.
    pub content: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub folders: Vec<Folder>,
    /// A computer on mains power does not fall asleep while the server is on.
    pub keep_awake: bool,
    /// Whether SSH was on before the server was. If not, the web control may have
    /// turned it on since, and it goes off with the server.
    pub ssh_before: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            folders: vec![],
            keep_awake: true,
            ssh_before: true,
        }
    }
}

impl Settings {
    pub fn load(paths: &Paths) -> Result<Settings, Failure> {
        match fs::read(&paths.settings) {
            Ok(b) => serde_json::from_slice(&b).map_err(|e| Failure::new("failed", e)),
            Err(e) if e.kind() == ErrorKind::NotFound => Ok(Settings::default()),
            Err(e) => Err(e.into()),
        }
    }

    pub fn save(&self, paths: &Paths) -> Result<(), Failure> {
        let text = serde_json::to_vec_pretty(self).map_err(|e| Failure::new("failed", e))?;
        write(&paths.settings, &text)
    }
}

/// Writes a file so that a power cut leaves the old one or the new one.
pub fn write(path: &Path, text: &[u8]) -> Result<(), Failure> {
    let dir = path
        .parent()
        .ok_or_else(|| Failure::new("failed", "no folder"))?;
    fs::create_dir_all(dir)?;
    let new = path.with_extension("new");
    let mut f = File::create(&new)?;
    f.set_permissions(fs::Permissions::from_mode(0o644))?;
    f.write_all(text)?;
    f.sync_all()?;
    fs::rename(&new, path)?;
    File::open(dir)?.sync_all()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_come_back() {
        let paths = Paths::below(&crate::run::tests::folder("settings"));
        let mut s = Settings::load(&paths).unwrap();
        assert!(s.keep_awake && s.folders.is_empty());
        s.keep_awake = false;
        s.folders.push(Folder {
            path: "/var/home/anna/Видео".into(),
            name: "Видео".into(),
            owner: 1000,
            content: "video".into(),
        });
        s.save(&paths).unwrap();
        assert_eq!(Settings::load(&paths).unwrap(), s);
        fs::write(&paths.settings, "{}").unwrap();
        assert!(Settings::load(&paths).unwrap().keep_awake);
        fs::write(&paths.settings, "broken").unwrap();
        assert!(Settings::load(&paths).is_err());
    }
}
