// SPDX-License-Identifier: MPL-2.0

//! Commands of the system; tests have a stand-in.

use crate::Failure;
use std::process::{Command, Stdio};

pub trait Run {
    /// Runs a program and gives its output; an exit code other than 0 is a failure.
    fn run(&self, program: &str, args: &[&str]) -> Result<String, Failure>;
}

pub struct System;

impl Run for System {
    fn run(&self, program: &str, args: &[&str]) -> Result<String, Failure> {
        let out = Command::new(program)
            .args(args)
            .env_clear()
            .env("PATH", "/usr/sbin:/usr/bin")
            .env("LANG", "C.UTF-8")
            .stdin(Stdio::null())
            .output()
            .map_err(|e| Failure::new("failed", format!("{program}: {e}")))?;
        if out.status.success() {
            return Ok(String::from_utf8_lossy(&out.stdout).into_owned());
        }
        let said = String::from_utf8_lossy(&out.stderr);
        Err(Failure::new(
            "failed",
            format!("{program} {}: {}", args.join(" "), said.trim()),
        ))
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use std::cell::RefCell;
    use std::path::PathBuf;

    /// A new empty folder of a test.
    pub fn folder(name: &str) -> PathBuf {
        let dir =
            std::env::temp_dir().join(format!("kinolune-server-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("state")).unwrap();
        std::fs::create_dir_all(dir.join("media")).unwrap();
        dir.canonicalize().unwrap()
    }

    /// Writes down what was asked and answers from `answer`.
    pub struct Fake<F: Fn(&str) -> Result<String, Failure>> {
        pub asked: RefCell<Vec<String>>,
        pub answer: F,
    }

    impl<F: Fn(&str) -> Result<String, Failure>> Fake<F> {
        pub fn new(answer: F) -> Self {
            Fake {
                asked: RefCell::new(vec![]),
                answer,
            }
        }
    }

    impl<F: Fn(&str) -> Result<String, Failure>> Run for Fake<F> {
        fn run(&self, program: &str, args: &[&str]) -> Result<String, Failure> {
            let line = format!("{program} {}", args.join(" "));
            self.asked.borrow_mut().push(line.clone());
            (self.answer)(&line)
        }
    }
}
