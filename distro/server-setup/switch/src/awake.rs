// SPDX-License-Identifier: MPL-2.0

//! A server that sleeps is off. While it is on, a computer on mains power does
//! not fall asleep by itself; on battery it does as its owner set it.

use crate::Paths;
use crate::settings::Settings;
use std::fs;
use std::process::{Child, Command, Stdio};
use std::thread::sleep;
use std::time::Duration;

/// A computer without a battery is on mains.
pub fn on_mains(paths: &Paths) -> bool {
    let read = |p: &std::path::Path, name| {
        fs::read_to_string(p.join(name))
            .unwrap_or_default()
            .trim()
            .to_string()
    };
    let (mut mains, mut battery) = (false, false);
    for e in fs::read_dir(&paths.power).into_iter().flatten().flatten() {
        let p = e.path();
        match read(&p, "type").as_str() {
            "Mains" | "USB" => mains |= read(&p, "online") == "1",
            // That of a mouse is no battery of the computer.
            "Battery" => battery |= read(&p, "scope") != "Device",
            _ => {}
        }
    }
    mains || !battery
}

/// Holds sleep back for as long as it runs.
pub fn keep(paths: &Paths) -> ! {
    let mut held: Option<Child> = None;
    loop {
        if held
            .as_mut()
            .is_some_and(|c| !matches!(c.try_wait(), Ok(None)))
        {
            held = None;
        }
        let want = Settings::load(paths).map_or(true, |s| s.keep_awake) && on_mains(paths);
        match (want, held.take()) {
            (true, None) => held = hold(),
            (false, Some(mut c)) => {
                let _ = c.kill();
                let _ = c.wait();
            }
            (_, same) => held = same,
        }
        sleep(Duration::from_secs(15));
    }
}

fn hold() -> Option<Child> {
    Command::new("/usr/bin/systemd-inhibit")
        .args([
            "--what=sleep",
            "--mode=block",
            "--who=Kinolune",
            "--why=The server is on",
            "/usr/bin/cat",
        ])
        // cat ends with this pipe, and the lock with it, however this process ends.
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .spawn()
        .map_err(|e| eprintln!("systemd-inhibit: {e}"))
        .ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mains_or_battery() {
        let paths = Paths::below(&crate::run::tests::folder("power"));
        assert!(on_mains(&paths), "a computer without any of it");
        let supply = |name: &str, files: &[(&str, &str)]| {
            let d = paths.power.join(name);
            fs::create_dir_all(&d).unwrap();
            for (f, v) in files {
                fs::write(d.join(f), format!("{v}\n")).unwrap();
            }
        };
        supply("hidpp", &[("type", "Battery"), ("scope", "Device")]);
        assert!(on_mains(&paths), "the battery of a mouse");
        supply("BAT0", &[("type", "Battery")]);
        supply("AC", &[("type", "Mains"), ("online", "0")]);
        assert!(!on_mains(&paths));
        supply("AC", &[("online", "1")]);
        assert!(on_mains(&paths));
    }
}
