// SPDX-License-Identifier: MPL-2.0

//! One error for the whole program: a text for the log, and what callers
//! tell apart.

use std::{fmt, io, path::Path};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Other,
    /// The pool is too full to keep room for replacing a disk.
    NoReserve,
    /// A person asked to stop.
    Stopped,
    /// The system asked to stop (SIGTERM), or it took too long.
    Canceled,
}

#[derive(Debug, Clone)]
pub struct Error {
    pub kind: Kind,
    text: String,
}

pub type Result<T, E = Error> = std::result::Result<T, E>;

impl Error {
    pub fn new(text: impl Into<String>) -> Self {
        Self::of(Kind::Other, text)
    }

    pub fn of(kind: Kind, text: impl Into<String>) -> Self {
        Self {
            kind,
            text: text.into(),
        }
    }

    /// What the system said about `op` on `path`.
    pub fn io(op: &str, path: impl AsRef<Path>, err: &io::Error) -> Self {
        Self::new(format!("{op} {}: {}", path.as_ref().display(), said(err)))
    }

    /// The same error with words before it.
    pub fn after(self, words: impl fmt::Display) -> Self {
        Self {
            text: format!("{words}: {}", self.text),
            ..self
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.text)
    }
}

impl std::error::Error for Error {}

impl From<io::Error> for Error {
    fn from(err: io::Error) -> Self {
        Self::new(said(&err))
    }
}

impl From<serde_json::Error> for Error {
    fn from(err: serde_json::Error) -> Self {
        Self::new(err.to_string())
    }
}

/// The words of the system without Rust's «(os error 2)».
pub fn said(err: &io::Error) -> String {
    let text = err.to_string();
    match text.split_once(" (os error ") {
        Some((words, _)) => {
            let mut c = words.chars();
            c.next().map_or_else(String::new, |first| {
                first.to_lowercase().collect::<String>() + c.as_str()
            })
        }
        None => text,
    }
}

/// Goes on after an error and tells them all at the end, one per line.
#[derive(Default)]
pub struct Errors(Vec<Error>);

impl Errors {
    pub fn add<T>(&mut self, r: Result<T>) {
        self.0.extend(r.err());
    }

    pub fn done(self) -> Result<()> {
        let kind = self.0.first().map(|e| e.kind);
        match kind {
            None => Ok(()),
            Some(kind) => {
                let all: Vec<_> = self.0.into_iter().map(|e| e.text).collect();
                Err(Error::of(kind, all.join("\n")))
            }
        }
    }
}
