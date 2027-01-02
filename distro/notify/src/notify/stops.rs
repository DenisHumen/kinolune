// SPDX-License-Identifier: MPL-2.0

//! How the computer went down the last time (BUG-852): nobody may have been
//! near a server without a screen.

use std::{collections::BTreeMap, fs};

use serde::{Deserialize, Serialize};

use super::{INFO, Notice, WARNING};
use crate::{
    error::{Error, Result},
    files,
    json::{self, is_default},
};

/// Started is called at every start of the system and stopped when it shuts
/// down in order.
pub struct Stops {
    /// "" on a real computer, a folder in tests.
    pub root: String,
    pub dir: String,
}

/// `stops.json`.
#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
struct State {
    /// The run that has not been shut down yet, "" after stopped.
    #[serde(skip_serializing_if = "is_default")]
    boot: String,
    /// Crashes that were told already: folders of systemd-pstore.
    #[serde(skip_serializing_if = "is_default")]
    crashes: Vec<String>,
}

/// Said in English, as what the kernel writes.
const HUNG: &str = "the system did not answer for two minutes (watchdog)";

const PANIC: &str = "Kernel panic - not syncing: ";

impl Stops {
    fn at(&self, path: &str) -> String {
        format!("{}/{path}", self.root)
    }

    fn file(&self) -> String {
        format!("{}/stops.json", self.dir)
    }

    fn load(&self) -> State {
        fs::read(self.file())
            .ok()
            .and_then(|data| json::parse(&data).ok())
            .unwrap_or_default()
    }

    fn save(&self, state: &State) -> Result<()> {
        files::make_dir(&self.dir, 0o770)?;
        let new = self.file() + ".new";
        // What it is for is a power cut.
        files::write_synced(&new, json::compact(state)?.as_bytes(), 0o640)?;
        files::rename(&new, &self.file())
    }

    /// Remembers this run. The notice says that the one before it did not end
    /// in order; it is good also when the run could not be remembered.
    pub fn started(&self) -> (Option<Notice>, Result<()>) {
        let path = self.at("proc/sys/kernel/random/boot_id");
        let boot = match fs::read_to_string(&path) {
            Ok(text) => text.trim().to_string(),
            Err(e) => return (None, Err(Error::io("open", path, &e))),
        };
        let was = self.load();
        if was.boot == boot {
            return (None, Ok(())); // The service was restarted, not the computer.
        }
        // After a failed update /var is the one from before it, taken from a
        // running system: that one was shut down in order.
        let cut = !was.boot.is_empty() && !files::exists(self.at("run/kinolune-var-restored"));
        let found = self.crashes();
        let mut new = found.iter().filter(|(dir, _)| !was.crashes.contains(dir));
        let crashed =
            |reason: &str| Notice::new("stop:crash", "crashed", WARNING, &[("reason", reason)]);
        let notice = match new.next_back() {
            Some((_, reason)) => Some(crashed(reason)),
            None if cut && self.watchdog() => Some(crashed(HUNG)),
            None if cut => Some(Notice::new("stop:cut", "stopped_hard", INFO, &[])),
            None => None,
        };
        let now = State {
            boot,
            crashes: found.into_keys().collect(),
        };
        (notice, self.save(&now))
    }

    /// The system shuts down in order.
    pub fn stopped(&self) -> Result<()> {
        self.save(&State {
            boot: String::new(),
            ..self.load()
        })
    }

    /// The last words of the kernel that systemd-pstore.service has saved, by
    /// folder; errors it lived on with are not among them.
    fn crashes(&self) -> BTreeMap<String, String> {
        let mut out = BTreeMap::new();
        let root = self.at("var/lib/systemd/pstore");
        let mut folders = vec![String::new()];
        while let Some(dir) = folders.pop() {
            let here = format!("{root}/{dir}");
            for name in files::names(&here) {
                let path = format!("{here}/{name}");
                let Ok(meta) = fs::symlink_metadata(&path) else {
                    continue;
                };
                if meta.is_dir() {
                    folders.push(if dir.is_empty() {
                        name
                    } else {
                        format!("{dir}/{name}")
                    });
                } else if meta.is_file()
                    && let Some(text) = files::text(&path)
                    && let Some(reason) = reason(&text)
                {
                    let dir = if dir.is_empty() { "." } else { &dir };
                    out.insert(dir.to_string(), reason);
                }
            }
        }
        out
    }

    /// The last restart was its work (WDIOF_CARDRESET), where the device tells.
    fn watchdog(&self) -> bool {
        let dir = self.at("sys/class/watchdog");
        files::names(&dir).iter().any(|name| {
            let text = files::text(&format!("{dir}/{name}/bootstatus")).unwrap_or_default();
            let text = text.trim();
            let status = match text.strip_prefix("0x") {
                Some(hex) => u32::from_str_radix(hex, 16),
                None => text.parse(),
            };
            status.is_ok_and(|s| s & 0x20 != 0)
        })
    }
}

/// The line without what the kernel puts before it: `<1>[  121.408211][ T1423] `.
fn without_prefix(line: &str) -> &str {
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    let mut line = line;
    if let Some((level, rest)) = line.strip_prefix('<').and_then(|l| l.split_once('>'))
        && digits(level)
    {
        line = rest;
    }
    if let Some((time, rest)) = line.strip_prefix('[').and_then(|l| l.split_once(']'))
        && let Some((secs, part)) = time.trim_start().split_once('.')
        && digits(secs)
        && digits(part)
    {
        line = rest;
        if let Some((_, rest)) = rest.strip_prefix('[').and_then(|l| l.split_once(']')) {
            line = rest;
        }
    }
    line.trim()
}

/// The panic and what led to it in one line, `None` without a panic.
fn reason(log: &str) -> Option<String> {
    const CAUSES: [&str; 6] = [
        "BUG: ",
        "kernel BUG at ",
        "Oops: ",
        "general protection fault",
        "watchdog: BUG",
        "VFS: ",
    ];
    let (mut cause, mut place, mut end) = (None, None, None);
    for line in log.lines().map(without_prefix) {
        if let Some(words) = line.strip_prefix(PANIC)
            && end.is_none()
        {
            end = Some(words);
        } else if cause.is_none() && CAUSES.iter().any(|c| line.starts_with(c)) {
            cause = Some(line);
        } else if place.is_none() && line.starts_with("RIP: ") {
            place = Some(line);
        }
    }
    let parts: Vec<_> = [cause, place, Some(end?)]
        .into_iter()
        .flatten()
        .filter(|p| !p.is_empty())
        .collect();
    let all: String = parts.join("; ").chars().take(300).collect();
    (!all.is_empty()).then_some(all)
}

#[cfg(test)]
mod tests {
    use super::*;

    const LOG: &str = "Panic#1 Part1
<4>[  120.000001] usb 1-1: a device of somebody
<1>[  121.408211][ T1423] BUG: kernel NULL pointer dereference, address: 0000000000000000
<4>[  121.408300][ T1423] RIP: 0010:sysrq_handle_crash+0x16/0x20
<0>[  121.500000][ T1423] Kernel panic - not syncing: Fatal exception
<0>[  121.500001][ T1423] Kernel Offset: disabled
";

    #[test]
    fn stops() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().to_str().unwrap().to_string();
        let put = |path: &str, text: &str| {
            let path = format!("{root}/{path}");
            fs::create_dir_all(files::dir(&path)).unwrap();
            fs::write(path, text).unwrap();
        };
        let s = Stops {
            dir: format!("{root}/var/lib/alpha/notify"),
            root: root.clone(),
        };
        let start = |boot: &str, code: &str| {
            put("proc/sys/kernel/random/boot_id", &format!("{boot}\n"));
            let (n, saved) = s.started();
            saved.unwrap();
            let n = n.unwrap_or_default();
            assert_eq!(n.code, code, "{boot}");
            n.params.get("reason").cloned().unwrap_or_default()
        };

        start("first", "");
        assert_eq!(files::text(&s.file()).unwrap(), r#"{"boot":"first"}"#);
        start("first", ""); // the service alone was restarted
        s.stopped().unwrap();
        assert_eq!(files::text(&s.file()).unwrap(), "{}");
        start("in order", "");
        start("the power was out", "stopped_hard");
        s.stopped().unwrap();

        // The kernel goes on after an oops.
        put(
            "var/lib/systemd/pstore/100/dmesg.txt",
            &LOG.replace(PANIC, ""),
        );
        start("after an oops", "");

        put("var/lib/systemd/pstore/200/001/dmesg.txt", LOG);
        assert_eq!(
            start("after a panic", "crashed"),
            "BUG: kernel NULL pointer dereference, address: 0000000000000000; RIP: 0010:sysrq_handle_crash+0x16/0x20; Fatal exception"
        );
        assert_eq!(
            files::text(&s.file()).unwrap(),
            r#"{"boot":"after a panic","crashes":["200/001"]}"#
        );
        s.stopped().unwrap();
        start("told once", "");

        // A new version that panics early never comes this far: the last run of
        // the old one had ended in order.
        s.stopped().unwrap();
        put(
            "var/lib/systemd/pstore/300/dmesg.txt",
            "<0>[    1.2] Kernel panic - not syncing: VFS: Unable to mount root fs on unknown-block(0,0)\n",
        );
        assert!(start("the old version again", "crashed").starts_with("VFS: "));

        put("sys/class/watchdog/watchdog0/bootstatus", "32\n");
        assert_eq!(start("after a hang", "crashed"), HUNG);
        put("sys/class/watchdog/watchdog0/bootstatus", "0\n");

        put("run/kinolune-var-restored", "");
        start("/var of a running system came back", "");
    }
}
