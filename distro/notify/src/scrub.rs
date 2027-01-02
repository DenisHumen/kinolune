// SPDX-License-Identifier: MPL-2.0

//! The monthly scrub: btrfs reads everything and puts right what it can.

use std::{
    io::{Read, pipe},
    process::{Command, Stdio},
    sync::mpsc::{RecvTimeoutError, channel},
    thread,
    time::{Duration, Instant},
};

use serde_json::Value;

use crate::{
    error::{Error, Kind, Result, said},
    log,
    notify::{CRITICAL, Notice, Store, WARNING},
    run::ended,
    storage::{Ctx, checked, count, read_only},
    sys,
    tasks::{self, Task},
};

/// Scrubs every mounted pool. Stopped by the system or by a person it is
/// neither good nor bad: the next one is in a month.
pub fn run(ctx: Ctx, store: &Store, limit: Duration) -> Result<()> {
    sys::watch_signals();
    let end = Instant::now() + limit;
    let task = Task {
        kind: "scrub".into(),
        can_stop: true,
        ..Task::default()
    };
    let done = tasks::Store::default().run(task, |stop_asked| {
        pools(ctx, store, &|| {
            if sys::terminated() {
                Err(Error::of(Kind::Canceled, "context canceled"))
            } else if stop_asked() {
                Err(Error::of(Kind::Stopped, "stopped by a person"))
            } else if Instant::now() > end {
                Err(Error::of(Kind::Canceled, "context deadline exceeded"))
            } else {
                Ok(())
            }
        })
    });
    match done {
        Err(e) if e.kind == Kind::Stopped || sys::terminated() => Ok(()),
        other => other,
    }
}

fn pools(ctx: Ctx, store: &Store, go_on: &dyn Fn() -> Result<()>) -> Result<()> {
    for pool in ctx.paths.list().iter().filter(|p| p.mounted) {
        let dir = ctx.paths.pool(&pool.name);
        if read_only(ctx.paths, &dir) {
            continue; // a disk is missing: nothing to compare with, nothing may be put right
        }
        let (out, err) = one(&dir, go_on)?;
        let found = Found::read(&out);
        log::info(
            "scrub",
            &[
                ("pool", pool.name.as_str().into()),
                ("errors", found.errors.into()),
                ("corrected", found.corrected.into()),
                ("uncorrectable", found.uncorrectable.into()),
                ("err", err.as_deref().map_or(Value::Null, Value::from)),
            ],
        );
        let key = format!("scrub:{}", pool.name);
        let all = found.errors + found.uncorrectable;
        if all == 0 && err.is_none() {
            let _ = store.resolve(&key);
            checked(ctx.paths, pool);
            continue;
        }
        // Errors fixed from a copy are a warning; what could not be fixed is
        // critical.
        let level = if found.uncorrectable > 0 || err.is_some() {
            CRITICAL
        } else {
            WARNING
        };
        let params = [("pool", pool.label()), ("errors", &all.to_string())];
        store.raise(Notice::new(key, "scrub_errors", level, &params))?;
    }
    Ok(())
}

/// Scrubs one pool: what btrfs said, and how it failed.
fn one(dir: &str, go_on: &dyn Fn() -> Result<()>) -> Result<(String, Option<String>)> {
    go_on()?;
    let (mut from, to) = pipe()?;
    let mut btrfs = Command::new("btrfs");
    btrfs
        .args(["scrub", "start", "-B", "-R", dir])
        .stdin(Stdio::null())
        .stdout(to.try_clone()?)
        .stderr(to);
    let child = btrfs.spawn();
    drop(btrfs); // and with it our end of the pipe
    let mut child = match child {
        Ok(child) => child,
        Err(e) => return Ok((String::new(), Some(said(&e)))),
    };
    let (send, output) = channel();
    thread::spawn(move || {
        let mut out = Vec::new();
        let _ = from.read_to_end(&mut out);
        let _ = send.send(out);
    });
    let mut stopped = Ok(());
    let out = loop {
        match output.recv_timeout(Duration::from_secs(1)) {
            Ok(out) => break out,
            Err(RecvTimeoutError::Disconnected) => break Vec::new(),
            Err(RecvTimeoutError::Timeout) => {}
        }
        if stopped.is_ok() {
            stopped = go_on();
            if stopped.is_err() {
                // Killing it would leave the kernel at work.
                let _ = Command::new("btrfs")
                    .args(["scrub", "cancel", dir])
                    .output();
            }
        }
    };
    let status = child.wait()?;
    stopped.and_then(|()| go_on())?;
    let err = (!status.success()).then(|| ended(status));
    Ok((String::from_utf8_lossy(&out).into_owned(), err))
}

/// What `btrfs scrub start -R` counted.
#[derive(Debug, Default, PartialEq)]
struct Found {
    errors: u64,
    corrected: u64,
    uncorrectable: u64,
}

impl Found {
    fn read(out: &str) -> Self {
        let mut found = Self::default();
        for (name, n) in out.lines().filter_map(|l| l.split_once(':')) {
            let Some(n) = count(n) else {
                continue;
            };
            match name.trim() {
                "corrected_errors" => found.corrected = found.corrected.saturating_add(n),
                "uncorrectable_errors" => {
                    found.uncorrectable = found.uncorrectable.saturating_add(n);
                }
                "read_errors" | "csum_errors" | "verify_errors" | "super_errors" => {
                    found.errors = found.errors.saturating_add(n);
                }
                _ => {}
            }
        }
        found
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counts() {
        let out = "UUID:             1a2b
Scrub started:    Sat Jan  2 03:00:00 2027
Status:           finished
	data_extents_scrubbed: 5
	read_errors: 1
	csum_errors: 20
	verify_errors: 0
	no_csum: 7
	super_errors: 0
	uncorrectable_errors: 3
	corrected_errors: 17
";
        let want = Found {
            errors: 21,
            corrected: 17,
            uncorrectable: 3,
        };
        assert_eq!(Found::read(out), want);
        let all = "read_errors: 18446744073709551615\ncsum_errors: 99999999999999999999\n";
        assert!(Found::read(all).errors >= i64::MAX as u64);
    }
}
