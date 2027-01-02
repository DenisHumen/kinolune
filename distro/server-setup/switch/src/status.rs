// SPDX-License-Identifier: MPL-2.0

//! How the server is now: for the window, without any rights.

use crate::run::Run;
use crate::settings::{Folder, Settings};
use crate::{Failure, Paths, TARGET, people};
use rustix::fs::{FlockOperation, flock};
use serde::{Deserialize, Serialize};
use std::fs::{self, File};

/// Without these it is no server. The rest may have its own trouble, and the
/// web control says which.
pub const MAIN: [&str; 3] = ["alpha-media.service", "alpha-admin.service", "smb.service"];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum State {
    Off,
    On,
    Starting,
    Stopping,
    /// The power went out halfway; kinolune-server-finish.service does the rest.
    Unfinished,
    /// On, but a main part does not work.
    Trouble,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Status {
    pub state: State,
    /// Main parts that do not work.
    pub failing: Vec<String>,
    pub folders: Vec<Folder>,
    pub keep_awake: bool,
    /// Who can sign in to the web control as an administrator.
    pub admins: Vec<String>,
    pub hostname: String,
}

pub fn read(paths: &Paths, run: &dyn Run) -> Result<Status, Failure> {
    let settings = Settings::load(paths)?;
    let (state, failing) = state(paths, run)?;
    Ok(Status {
        state,
        failing,
        folders: settings.folders,
        keep_awake: settings.keep_awake,
        admins: people::admins(paths),
        hostname: fs::read_to_string(&paths.hostname)
            .unwrap_or_default()
            .trim()
            .to_string(),
    })
}

fn state(paths: &Paths, run: &dyn Run) -> Result<(State, Vec<String>), Failure> {
    if let Ok(intent) = fs::read_to_string(&paths.pending) {
        return Ok((
            match (busy(paths), intent.trim()) {
                (true, "off") => State::Stopping,
                (true, _) => State::Starting,
                (false, _) => State::Unfinished,
            },
            vec![],
        ));
    }
    let active = active(run, &[TARGET, MAIN[0], MAIN[1], MAIN[2]])?;
    if active[0] != "active" {
        return Ok((State::Off, vec![]));
    }
    // systemctl answers in the order it was asked.
    let of = |bad: fn(&str) -> bool| -> Vec<String> {
        MAIN.iter()
            .zip(&active[1..])
            .filter(|(_, a)| bad(a))
            .map(|(u, _)| u.to_string())
            .collect()
    };
    let failing = of(|a| !matches!(a, "active" | "activating" | "reloading"));
    Ok(if !failing.is_empty() {
        (State::Trouble, failing)
    } else if !of(|a| a == "activating").is_empty() {
        (State::Starting, vec![])
    } else {
        (State::On, vec![])
    })
}

/// ActiveState of every unit, in the same order.
pub fn active(run: &dyn Run, units: &[&str]) -> Result<Vec<String>, Failure> {
    let mut args = vec!["show", "--property=ActiveState", "--value"];
    args.extend(units);
    let out = run.run("systemctl", &args)?;
    let states: Vec<String> = out
        .lines()
        .filter(|l| !l.is_empty())
        .map(str::to_string)
        .collect();
    if states.len() != units.len() {
        return Err(Failure::new("failed", format!("systemctl: {out}")));
    }
    Ok(states)
}

fn busy(paths: &Paths) -> bool {
    File::open(&paths.lock).is_ok_and(|f| flock(&f, FlockOperation::NonBlockingLockShared).is_err())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::run::tests::{Fake, folder};

    #[test]
    fn states() {
        let paths = Paths::below(&folder("status"));
        fs::write(&paths.hostname, "kinolune-tv\n").unwrap();
        let now = |answer: &'static str| {
            let s = read(&paths, &Fake::new(move |_| Ok(answer.into()))).unwrap();
            (s.state, s.failing.len())
        };
        assert_eq!(
            now("inactive\n\ninactive\n\ninactive\n\ninactive\n"),
            (State::Off, 0)
        );
        assert_eq!(
            now("active\n\nactive\n\nactive\n\nactive\n"),
            (State::On, 0)
        );
        assert_eq!(
            now("active\n\nactivating\n\nactive\n\nactive\n"),
            (State::Starting, 0)
        );
        assert_eq!(
            now("active\n\nactive\n\nfailed\n\ninactive\n"),
            (State::Trouble, 2)
        );
        assert!(read(&paths, &Fake::new(|_| Ok(String::new()))).is_err());
        // The power went out while it was being turned on.
        fs::write(&paths.pending, "on").unwrap();
        fs::write(&paths.lock, "").unwrap();
        assert_eq!(now(""), (State::Unfinished, 0));
        let held = File::open(&paths.lock).unwrap();
        flock(&held, FlockOperation::LockExclusive).unwrap();
        assert_eq!(now(""), (State::Starting, 0));
        fs::write(&paths.pending, "off").unwrap();
        assert_eq!(now(""), (State::Stopping, 0));
    }
}
