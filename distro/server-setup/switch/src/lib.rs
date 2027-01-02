// SPDX-License-Identifier: MPL-2.0

//! The server inside Kinolune OS Desktop (DIST-062): turning it on and off,
//! and the folders of people it shows. What the server itself does is not
//! here: it is the same media server and web control as in Kinolune OS Server.

pub mod awake;
pub mod folders;
pub mod people;
pub mod run;
pub mod settings;
pub mod status;
pub mod turn;

use std::fmt;
use std::path::PathBuf;

/// The target that is the server: on is enabled and active.
pub const TARGET: &str = "kinolune-server.target";

/// Why something was not done: a word for the window, which has the sentence
/// in the language of the person, and details for it and for the journal.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Failure {
    pub code: &'static str,
    pub detail: String,
}

impl Failure {
    pub fn new(code: &'static str, detail: impl fmt::Display) -> Self {
        Failure {
            code,
            detail: detail.to_string(),
        }
    }
}

impl fmt::Display for Failure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.code, self.detail)
    }
}

impl std::error::Error for Failure {}

impl From<std::io::Error> for Failure {
    fn from(e: std::io::Error) -> Self {
        Failure::new("failed", e)
    }
}

/// Where things are; tests have them below a folder of their own.
#[derive(Debug, Clone)]
pub struct Paths {
    /// What people chose, readable by everybody (folders, staying awake).
    pub settings: PathBuf,
    /// "on" or "off" while that is being done: it is finished after a power cut.
    pub pending: PathBuf,
    pub lock: PathBuf,
    /// The Media share and the libraries.
    pub media: PathBuf,
    pub passwd: PathBuf,
    pub group: PathBuf,
    pub hostname: PathBuf,
    pub proc: PathBuf,
    pub power: PathBuf,
}

impl Default for Paths {
    fn default() -> Self {
        Paths {
            settings: "/var/lib/kinolune-server/settings.json".into(),
            pending: "/var/lib/kinolune-server/pending".into(),
            lock: "/run/kinolune-server.lock".into(),
            media: "/var/srv/media".into(),
            passwd: "/etc/passwd".into(),
            group: "/etc/group".into(),
            hostname: "/proc/sys/kernel/hostname".into(),
            proc: "/proc".into(),
            power: "/sys/class/power_supply".into(),
        }
    }
}

impl Paths {
    /// All of it below `root`, for tests.
    pub fn below(root: &std::path::Path) -> Self {
        Paths {
            settings: root.join("state/settings.json"),
            pending: root.join("state/pending"),
            lock: root.join("lock"),
            media: root.join("media"),
            passwd: root.join("passwd"),
            group: root.join("group"),
            hostname: root.join("hostname"),
            proc: root.join("proc"),
            power: root.join("power"),
        }
    }
}
