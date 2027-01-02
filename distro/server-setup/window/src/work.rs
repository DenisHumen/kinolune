// SPDX-License-Identifier: MPL-2.0

//! What the window asks of the system, each in a thread of its own.

use crate::model::{Answer, Ask, Model, Offer};
use kinolune_server::run::System;
use kinolune_server::{Paths, folders, people, status};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::mpsc::Sender;
use std::thread::{sleep, spawn};
use std::time::Duration;

const SWITCH: &str = "/usr/libexec/kinolune/kinolune-server-switch";

pub type Wake = std::sync::Arc<dyn Fn() + Send + Sync>;

/// The person at the computer and the folders worth offering.
pub fn model() -> Model {
    let paths = Paths::default();
    let uid = rustix::process::getuid().as_raw();
    let me = people::all(&paths).into_iter().find(|p| p.uid == uid);
    let home = me
        .as_ref()
        .and_then(|p| p.home.canonicalize().ok())
        .unwrap_or_else(|| PathBuf::from("/"));
    let dirs = std::env::var_os("XDG_CONFIG_HOME")
        .map_or_else(|| home.join(".config"), PathBuf::from)
        .join("user-dirs.dirs");
    let dirs = std::fs::read_to_string(dirs).unwrap_or_default();
    Model {
        offers: folders::suggest(&home, &dirs)
            .into_iter()
            .map(|(path, content)| Offer {
                path,
                content: content.into(),
                chosen: true,
            })
            .collect(),
        person: me.map(|p| p.name).unwrap_or_default(),
        // kinolune-session-user notes who has none.
        no_password: Path::new("/run/kinolune/nolock")
            .join(uid.to_string())
            .exists(),
        ..Default::default()
    }
}

/// Looks at the server again and again: somebody else may turn it on or off.
pub fn watch(to: Sender<Answer>, wake: Wake) {
    spawn(move || {
        let paths = Paths::default();
        let mut last = None;
        loop {
            match status::read(&paths, &System) {
                Ok(s) if last.as_ref() != Some(&s) => {
                    last = Some(s.clone());
                    if to.send(Answer::Status(Box::new(s))).is_err() {
                        return;
                    }
                    wake();
                }
                Ok(_) => {}
                Err(e) => eprintln!("{e}"),
            }
            sleep(Duration::from_millis(1500));
        }
    });
}

pub fn ask(a: Ask, to: Sender<Answer>, wake: Wake) {
    spawn(move || {
        let answer = match a {
            Ask::Switch(args) => Some(Answer::Switched(switch(&args))),
            Ask::ChooseFolder => Some(Answer::Folder(choose())),
            Ask::Open(address) => {
                run("xdg-open", &[address]);
                None
            }
            Ask::Users => {
                run("systemsettings", &["kcm_users"]);
                None
            }
        };
        if let Some(answer) = answer
            && to.send(answer).is_ok()
        {
            wake();
        }
    });
}

fn run(program: &str, args: &[&str]) {
    if let Err(e) = Command::new(program)
        .args(args)
        .stdin(Stdio::null())
        .status()
    {
        eprintln!("{program}: {e}");
    }
}

/// The window of Plasma for choosing a folder.
fn choose() -> Option<PathBuf> {
    let home = std::env::var_os("HOME").unwrap_or_default();
    let out = Command::new("kdialog")
        .arg("--getexistingdirectory")
        .arg(home)
        .stderr(Stdio::null())
        .output()
        .ok()?;
    let path = String::from_utf8(out.stdout).ok()?;
    let path = path.trim_end_matches('\n');
    (out.status.success() && !path.is_empty()).then(|| {
        let p = PathBuf::from(path);
        p.canonicalize().unwrap_or(p)
    })
}

fn switch(args: &[String]) -> Option<(String, String)> {
    let out = Command::new("pkexec")
        .arg(SWITCH)
        .args(args)
        .stdin(Stdio::null())
        .output();
    match out {
        Ok(o) => result(
            o.status.code(),
            &String::from_utf8_lossy(&o.stdout),
            &String::from_utf8_lossy(&o.stderr),
        ),
        Err(e) => Some(("failed".into(), e.to_string())),
    }
}

/// 126: the person closed the question; 127: not allowed (pkexec).
fn result(code: Option<i32>, out: &str, err: &str) -> Option<(String, String)> {
    if code == Some(0) {
        return None;
    }
    if let Some(v) = out
        .lines()
        .last()
        .and_then(|l| serde_json::from_str::<serde_json::Value>(l).ok())
    {
        let get = |k: &str| v[k].as_str().unwrap_or_default().to_string();
        return Some((get("error"), get("detail")));
    }
    match code {
        Some(126 | 127) => Some(("not_allowed".into(), String::new())),
        _ => Some(("failed".into(), err.trim().into())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn answers_of_the_switch() {
        let s = |a: &str, b: &str| Some((a.to_string(), b.to_string()));
        assert_eq!(result(Some(0), "", ""), None);
        assert_eq!(
            result(
                Some(1),
                "{\"error\":\"port_busy\",\"detail\":\"80\"}\n",
                "x"
            ),
            s("port_busy", "80")
        );
        assert_eq!(result(Some(126), "", "dismissed"), s("not_allowed", ""));
        assert_eq!(result(None, "", "killed\n"), s("failed", "killed"));
    }
}
