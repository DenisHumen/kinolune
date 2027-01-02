// SPDX-License-Identifier: MPL-2.0
//! Kinolune OS Desktop (DIST-060): puts our icons on the desktop of a person, each of them once.
//! Runs before every graphical session (kinolune-desktop-icons.service).
//!
//! Which ones: names of applications, one per line, in `/usr/share/kinolune-os/desktop-icons.d`.
//! An icon the person removed stays away: what was put is remembered in
//! `~/.local/state/kinolune-desktop/icons`. An icon that a later version of the system adds
//! appears after the update. A program that is not in the system is skipped until it is.
//! The icon is a copy of the entry in the menu with the right to run, which the desktop opens
//! without a question; a link would be drawn with an arrow and in italics.

use std::collections::BTreeSet;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::{fs, io, io::Write};

use kinolune_desktop_tools::{absolute, state_home, write_whole};

const LISTS: &str = "/usr/share/kinolune-os/desktop-icons.d";
const APPLICATIONS: &str = "/usr/share/applications";

fn lines(text: &str) -> impl Iterator<Item = &str> {
    text.lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#'))
}

/// The names of all lists, in the order of the files. A name is a file name, not a path.
fn wanted(folder: &Path) -> io::Result<Vec<String>> {
    let mut files: Vec<PathBuf> = fs::read_dir(folder)?.map(|e| e.map(|e| e.path())).collect::<Result<_, _>>()?;
    files.sort();
    let mut names = Vec::new();
    for file in files {
        let text = fs::read_to_string(file)?;
        names.extend(lines(&text).filter(|n| !n.contains('/')).map(str::to_owned));
    }
    Ok(names)
}

fn put(names: &[String], applications: &Path, desktop: &Path, state: &Path) -> io::Result<()> {
    let known = fs::read_to_string(state).unwrap_or_default();
    let mut done: BTreeSet<&str> = lines(&known).collect();
    let before = done.len();
    for name in names {
        let program = applications.join(name);
        if done.contains(name.as_str()) || !program.exists() {
            continue;
        }
        fs::create_dir_all(desktop)?;
        let text = fs::read(&program)?;
        match fs::OpenOptions::new().write(true).create_new(true).mode(0o755).open(desktop.join(name)) {
            Ok(mut file) => file.write_all(&text)?,
            // A file of the person with this name stays as it is.
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e),
        }
        done.insert(name);
    }
    if done.len() == before {
        return Ok(());
    }
    write_whole(state, &(done.into_iter().collect::<Vec<_>>().join("\n") + "\n"))
}

/// The folder of the desktop: its name depends on the language. `None`: the person has none.
fn desktop() -> Option<PathBuf> {
    let home = absolute("HOME")?;
    let out = Command::new("xdg-user-dir").arg("DESKTOP").output().ok()?;
    let folder = PathBuf::from(String::from_utf8(out.stdout).ok()?.trim_end_matches('\n'));
    (folder.is_absolute() && folder != home).then_some(folder)
}

fn main() -> ExitCode {
    let (Some(desktop), Some(state)) = (desktop(), state_home()) else {
        eprintln!("kinolune-desktop-icons: no folder of the desktop, nothing to do");
        return ExitCode::SUCCESS;
    };
    let state = state.join("kinolune-desktop/icons");
    match wanted(Path::new(LISTS)).and_then(|names| put(&names, Path::new(APPLICATIONS), &desktop, &state)) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("kinolune-desktop-icons: {e}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("kn-icons-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("apps")).unwrap();
        dir
    }

    #[test]
    fn an_icon_is_put_once_and_a_new_one_after_an_update() {
        let t = folder("once");
        let (apps, desktop, state) = (t.join("apps"), t.join("Рабочий стол"), t.join("state/icons"));
        fs::write(apps.join("a.desktop"), "a").unwrap();
        let names = ["a.desktop".to_owned(), "b.desktop".to_owned()];

        put(&names, &apps, &desktop, &state).unwrap();
        let icon = desktop.join("a.desktop");
        assert_eq!(fs::read_to_string(&icon).unwrap(), "a");
        assert_ne!(fs::metadata(&icon).unwrap().permissions().mode() & 0o100, 0, "the desktop would ask");
        assert!(!desktop.join("b.desktop").exists(), "an icon without a program");

        // The person removes the icon; the next version brings the second program.
        fs::remove_file(&icon).unwrap();
        fs::write(apps.join("b.desktop"), "").unwrap();
        put(&names, &apps, &desktop, &state).unwrap();
        assert!(!icon.exists(), "a removed icon came back");
        assert!(desktop.join("b.desktop").exists());
        fs::remove_dir_all(t).unwrap();
    }

    #[test]
    fn a_file_of_the_person_is_not_replaced() {
        let t = folder("own");
        let (apps, desktop, state) = (t.join("apps"), t.join("Desktop"), t.join("icons"));
        fs::write(apps.join("a.desktop"), "").unwrap();
        fs::create_dir_all(&desktop).unwrap();
        fs::write(desktop.join("a.desktop"), "mine").unwrap();
        put(&["a.desktop".to_owned()], &apps, &desktop, &state).unwrap();
        assert_eq!(fs::read_to_string(desktop.join("a.desktop")).unwrap(), "mine");
        fs::remove_dir_all(t).unwrap();
    }

    #[test]
    fn lists_are_read_in_order_without_comments_and_paths() {
        let t = folder("lists");
        fs::write(t.join("20-b"), "# SPDX\n\nb.desktop\n../etc/x.desktop\n").unwrap();
        fs::write(t.join("10-a"), "a.desktop\n").unwrap();
        fs::remove_dir(t.join("apps")).unwrap();
        assert_eq!(wanted(&t).unwrap(), ["a.desktop", "b.desktop"]);
        fs::remove_dir_all(t).unwrap();
    }
}
