// SPDX-License-Identifier: MPL-2.0
//! Opening a `kinolune://` link from the agent: start the app with the link
//! as its argument. A second start hands it to an open window and quits
//! (the runners, UI-022), so this works whether the app is open or not.

use std::path::PathBuf;
use std::process::Stdio;

use crate::program;

/// Opens links in the app.
pub trait Launcher: Send + Sync {
    /// Opens `link`.
    fn open(&self, link: &str) -> std::io::Result<()>;
}

/// Starts the app executable with the link.
#[derive(Debug, Clone)]
pub struct ExeLauncher {
    exe: PathBuf,
}

impl ExeLauncher {
    /// Launcher of `exe`.
    pub fn new(exe: impl Into<PathBuf>) -> Self {
        Self { exe: exe.into() }
    }
}

impl Launcher for ExeLauncher {
    fn open(&self, link: &str) -> std::io::Result<()> {
        let mut child = program::command(&self.exe)
            .arg(link)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()?;
        // Reap it in the background: the agent lives on.
        std::thread::spawn(move || {
            let _ = child.wait();
        });
        Ok(())
    }
}
