// SPDX-License-Identifier: MPL-2.0

//! System commands, without a shell and with a clean environment.

use std::{
    env,
    io::Read,
    os::unix::process::{CommandExt, ExitStatusExt},
    process::{Command, ExitStatus, Stdio},
    sync::{Mutex, PoisonError},
    thread,
};

use crate::{
    error::{Error, Result, said},
    files,
};

/// What a command said, also when it failed: many callers want the words of
/// btrfs then.
pub struct Ran {
    /// The answer; of a command that failed, all it said.
    pub out: String,
    pub err: Option<Error>,
}

impl Ran {
    pub fn ok(self) -> Result<String> {
        match self.err {
            None => Ok(self.out),
            Some(e) => Err(e),
        }
    }

    /// The error with `words` before it and what the command said after it.
    pub fn or_said(self, words: impl std::fmt::Display) -> Result<String> {
        match self.err {
            None => Ok(self.out),
            Some(e) => Err(Error::new(format!("{words}: {e}: {}", self.out.trim()))),
        }
    }
}

/// Tests answer in the place of the system.
pub trait Runner {
    fn run(&self, name: &str, args: &[&str]) -> Ran;
}

pub struct System;

impl Runner for System {
    fn run(&self, name: &str, args: &[&str]) -> Ran {
        run(name, args).unwrap_or_else(|e| Ran {
            out: String::new(),
            err: Some(e.after(line(name, args))),
        })
    }
}

/// A command as the log names it.
pub fn line(name: &str, args: &[&str]) -> String {
    format!("{name} {}", args.join(" "))
}

/// The program `name` in the `PATH` of this process, not in the one that the
/// command gets.
pub fn look_path(name: &str) -> Result<String> {
    if name.contains('/') {
        return Ok(name.into());
    }
    let path = env::var("PATH").unwrap_or_default();
    path.split(':')
        .filter(|dir| dir.starts_with('/'))
        .map(|dir| format!("{dir}/{name}"))
        .find(|p| is_program(p))
        .ok_or_else(|| {
            Error::new(format!(
                "exec: {name:?}: executable file not found in $PATH"
            ))
        })
}

fn is_program(path: &str) -> bool {
    use std::os::unix::fs::PermissionsExt;
    std::fs::metadata(path).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}

fn run(name: &str, args: &[&str]) -> Result<Ran> {
    let mut child = Command::new(look_path(name)?)
        .arg0(name)
        .args(args)
        .env_clear()
        .envs([("PATH", "/usr/sbin:/usr/bin"), ("LANG", "C.UTF-8")])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| Error::new(said(&e)))?;
    // What a command says besides its answer must not get into the answer: a
    // warning would spoil JSON (DIST-075). In the words of an error both
    // stand in the order they came.
    let all = Mutex::new(Vec::new());
    let (stdout, stderr) = (child.stdout.take(), child.stderr.take());
    let answer = thread::scope(|s| {
        let other = s.spawn(|| stderr.map(|r| copy(r, &all)));
        let answer = stdout.map(|r| copy(r, &all)).unwrap_or_default();
        let _ = other.join();
        answer
    });
    let status = child.wait()?;
    if status.success() {
        return Ok(Ran {
            out: String::from_utf8_lossy(&answer).into_owned(),
            err: None,
        });
    }
    let all = all.into_inner().unwrap_or_else(PoisonError::into_inner);
    let out = String::from_utf8_lossy(&all).into_owned();
    let msg = out.trim();
    let msg = &msg[..msg.floor_char_boundary(400)];
    let err = Error::new(format!("{}: {}: {msg}", line(name, args), ended(status)));
    Ok(Ran {
        out,
        err: Some(err),
    })
}

/// Reads to the end; `all` gets every piece as it comes.
fn copy(mut from: impl Read, all: &Mutex<Vec<u8>>) -> Vec<u8> {
    let (mut out, mut buf) = (Vec::new(), [0; 8192]);
    while let Ok(n @ 1..) = from.read(&mut buf) {
        out.extend_from_slice(&buf[..n]);
        all.lock()
            .unwrap_or_else(PoisonError::into_inner)
            .extend_from_slice(&buf[..n]);
    }
    out
}

/// The signals by number. People read these words in the history of the tasks.
const SIGNALS: [&str; 16] = [
    "signal 0",
    "hangup",
    "interrupt",
    "quit",
    "illegal instruction",
    "trace/breakpoint trap",
    "aborted",
    "bus error",
    "floating point exception",
    "killed",
    "user defined signal 1",
    "segmentation fault",
    "user defined signal 2",
    "broken pipe",
    "alarm clock",
    "terminated",
];

/// How a command ended, in the words of the log.
pub fn ended(status: ExitStatus) -> String {
    match (status.code(), status.signal()) {
        (Some(code), _) => format!("exit status {code}"),
        (_, Some(signal)) => {
            let name = usize::try_from(signal).ok().and_then(|n| SIGNALS.get(n));
            let core = if status.core_dumped() {
                " (core dumped)"
            } else {
                ""
            };
            match name {
                Some(name) => format!("signal: {name}{core}"),
                None => format!("signal: signal {signal}{core}"),
            }
        }
        _ => "ended in an unknown way".into(),
    }
}

/// Runs commands by systemd, in the mount namespace of the system: the
/// helpers of the admin have one of their own.
pub struct Outside<'a>(pub &'a dyn Runner);

impl Runner for Outside<'_> {
    fn run(&self, name: &str, args: &[&str]) -> Ran {
        let mut all = vec!["--wait", "--collect", "--quiet", name];
        all.extend_from_slice(args);
        self.0.run("systemd-run", &all)
    }
}

/// The kernel name behind a link such as `/dev/md/media`, or "".
pub fn kernel_name(link: &str) -> String {
    files::real(link).map_or_else(|_| String::new(), |p| files::base(&p).into())
}

#[cfg(test)]
pub mod tests {
    use std::cell::RefCell;

    use super::*;

    /// Answers by the beginning of the command and remembers what ran.
    #[derive(Default)]
    pub struct Fake {
        pub answers: RefCell<Vec<(String, Result<String>)>>,
        pub ran: RefCell<Vec<String>>,
    }

    impl Fake {
        pub fn new(answers: &[(&str, &str)]) -> Self {
            let f = Self::default();
            for (k, v) in answers {
                f.say(k, v);
            }
            f
        }

        /// From now on commands that begin with `start` get `answer`.
        pub fn say(&self, start: &str, answer: &str) {
            self.set(start, Ok(answer.into()));
        }

        pub fn fail(&self, start: &str) {
            self.set(start, Err(Error::new("exit status 1")));
        }

        fn set(&self, start: &str, answer: Result<String>) {
            let mut all = self.answers.borrow_mut();
            all.retain(|(k, _)| k != start);
            all.push((start.into(), answer));
        }

        /// How many commands contain `part`.
        pub fn count(&self, part: &str) -> usize {
            self.ran
                .borrow()
                .iter()
                .filter(|l| l.contains(part))
                .count()
        }
    }

    impl Runner for Fake {
        fn run(&self, name: &str, args: &[&str]) -> Ran {
            let line = line(name, args);
            self.ran.borrow_mut().push(line.clone());
            // The longest beginning knows best.
            let all = self.answers.borrow();
            let found = all
                .iter()
                .filter(|(k, _)| line.starts_with(k.as_str()))
                .max_by_key(|(k, _)| k.len());
            match found {
                Some((_, Err(e))) => Ran {
                    out: String::new(),
                    err: Some(e.clone()),
                },
                Some((_, Ok(out))) => Ran {
                    out: out.clone(),
                    err: None,
                },
                None => Ran {
                    out: if name == "blkid" { "1111-2222\n" } else { "" }.into(),
                    err: None,
                },
            }
        }
    }

    #[test]
    fn answers_and_errors() {
        let r = System.run("sh", &["-c", "echo yes; echo noise >&2"]);
        assert_eq!((r.out.as_str(), r.err.is_none()), ("yes\n", true));
        let r = System.run("sh", &["-c", "echo one; sleep 0.1; echo two >&2; exit 3"]);
        assert_eq!(r.out, "one\ntwo\n");
        let err = r.err.unwrap().to_string();
        assert!(err.ends_with("exit 3: exit status 3: one\ntwo"), "{err}");
        let err = System.run("sh", &["-c", "kill -9 $$"]).ok().unwrap_err();
        assert!(err.to_string().ends_with(": signal: killed: "), "{err}");
        let r = System.run("sh", &["-c", "echo $PATH$LANG$HOME"]);
        assert_eq!(r.out, "/usr/sbin:/usr/binC.UTF-8\n");
        let err = System.run("no-such-program", &["x"]).ok().unwrap_err();
        assert_eq!(
            err.to_string(),
            "no-such-program x: exec: \"no-such-program\": executable file not found in $PATH"
        );
    }
}
