// SPDX-License-Identifier: MPL-2.0

//! The server's history of what was done and what runs now (DIST-066). The
//! pages of `alpha-admin` read it; this program writes its own tasks there.
//!
//! What runs also has a file on tmpfs, which its program keeps locked: the
//! kernel lets go of the lock when the program ends, however it ends.

use std::{
    fs::{self, File, OpenOptions, Permissions},
    io::{ErrorKind, Read},
    os::unix::fs::{OpenOptionsExt, PermissionsExt},
    thread,
    time::{Duration, Instant},
};

use serde::{Deserialize, Serialize};

use crate::{
    error::{Error, Kind, Result},
    files::{self, Temp},
    json::{self, is_default},
    time::Time,
};

pub const RUNNING: &str = "running";
pub const OK: &str = "ok";
pub const FAILED: &str = "failed";
/// By a person.
pub const STOPPED: &str = "stopped";
/// The program or the server went down in the middle.
pub const CUT: &str = "cut";

/// A task of the history; the order of the fields is that of the file.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Task {
    pub id: String,
    /// A stable code (`scrub`, `pool_replace`), worded by the pages.
    pub kind: String,
    #[serde(skip_serializing_if = "is_default")]
    pub object: String,
    #[serde(skip_serializing_if = "is_default")]
    pub disk: String,
    /// Who began it; empty: the server itself.
    #[serde(skip_serializing_if = "is_default")]
    pub user: String,
    pub start: Time,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub end: Option<Time>,
    pub state: String,
    #[serde(skip_serializing_if = "is_default")]
    pub error: String,
    #[serde(skip_serializing_if = "is_default")]
    pub code: String,
    /// A stop is safe, what was done stays whole.
    #[serde(skip_serializing_if = "is_default")]
    pub can_stop: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub progress: Option<f64>,
    #[serde(skip_serializing_if = "is_default")]
    pub reboot: bool,
    #[serde(skip_serializing_if = "is_default")]
    pub boot: String,
}

const MAX_COUNT: usize = 1000;
const MAX_AGE: Duration = Duration::from_secs(180 * 24 * 3600);

/// The history must not hold up the work it tells about.
const LOCK_WAIT: Duration = Duration::from_secs(10);

pub struct Store {
    pub dir: String,
    pub live: String,
}

impl Default for Store {
    fn default() -> Self {
        Self {
            dir: "/var/lib/alpha/tasks".into(),
            live: "/run/kinolune-tasks".into(),
        }
    }
}

/// A task of this program that runs.
pub struct Active<'a> {
    store: &'a Store,
    task: Task,
    /// Its lock says that this program is alive.
    _file: File,
}

impl Store {
    fn path(&self) -> String {
        format!("{}/tasks.json", self.dir)
    }

    fn read(&self) -> Result<Vec<Task>> {
        let path = self.path();
        // Without following a link: root reads here what the web daemon may
        // have put there.
        let f = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(&path);
        let mut data = Vec::new();
        match f {
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(Vec::new()),
            Err(e) => return Err(Error::io("open", path, &e)),
            Ok(f) => f.take(4 << 20).read_to_end(&mut data)?,
        };
        // Damaged: the history begins anew, the work goes on.
        Ok(json::parse(&data).unwrap_or_default())
    }

    /// Changes the history under its lock; `f` says whether it did.
    fn change(&self, f: impl FnOnce(&mut Vec<Task>) -> bool) -> Result<()> {
        let path = format!("{}/lock", self.dir);
        let lock = files::open_lock(&path, 0o660, true)?;
        // Whatever the umask; only its owner can.
        let _ = lock.set_permissions(Permissions::from_mode(0o660));
        let end = Instant::now() + LOCK_WAIT;
        while let Err(e) = lock.try_lock() {
            if Instant::now() > end {
                return Err(Error::new(format!("lock {path}: {e}")));
            }
            thread::sleep(Duration::from_millis(10));
        }
        let mut list = self.read()?;
        if !f(&mut list) {
            return Ok(());
        }
        let old = Time::now().utc_seconds() - MAX_AGE;
        list.retain(|t| t.state == RUNNING || t.start >= old);
        let mut extra = list.len().saturating_sub(MAX_COUNT);
        list.retain(|t| {
            let goes = extra > 0 && t.state != RUNNING;
            extra -= usize::from(goes);
            !goes
        });
        let data = json::compact(&list)? + "\n";
        Temp::new(&self.dir, ".tasks-")?.put(&self.path(), data.as_bytes(), 0o660, false)
    }

    fn live(&self, id: &str) -> String {
        format!("{}/{id}", self.live)
    }

    fn stop(&self, id: &str) -> String {
        format!("{}/{id}.stop", self.live)
    }

    /// Notes that `task` has begun.
    pub fn begin(&self, mut task: Task) -> Result<Active<'_>> {
        task.id = files::hex(8)?;
        task.state = RUNNING.into();
        task.start = Time::now().utc_seconds();
        task.boot = files::text("/proc/sys/kernel/random/boot_id")
            .unwrap_or_default()
            .trim()
            .into();
        // Locked before anybody can read of it.
        let path = self.live(&task.id);
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create_new(true)
            .mode(0o640)
            .open(&path)
            .map_err(|e| Error::io("open", &path, &e))?;
        let _ = file.set_permissions(Permissions::from_mode(0o640));
        let noted = file.lock().map_err(Error::from).and_then(|()| {
            self.change(|all| {
                all.push(task.clone());
                true
            })
        });
        if let Err(e) = noted {
            let _ = fs::remove_file(&path);
            return Err(e);
        }
        Ok(Active {
            store: self,
            task,
            _file: file,
        })
    }

    /// Runs `f` as a task. `f` asks the closure it gets whether a person
    /// wants it to stop. Without a history (the folder is not there) the work
    /// is done all the same.
    pub fn run(&self, task: Task, f: impl FnOnce(&dyn Fn() -> bool) -> Result<()>) -> Result<()> {
        let Ok(active) = self.begin(task) else {
            return f(&|| false);
        };
        let done = f(&|| active.stop_asked());
        let (state, why) = match &done {
            Ok(()) => (OK, String::new()),
            Err(e) => match e.kind {
                Kind::Stopped => (STOPPED, String::new()),
                Kind::Canceled => (CUT, String::new()),
                _ => (FAILED, e.to_string()),
            },
        };
        let _ = active.end(state, &why);
        done
    }
}

impl Active<'_> {
    fn stop_asked(&self) -> bool {
        self.task.can_stop && files::exists(self.store.stop(&self.task.id))
    }

    /// Ends the task: its state and, if it failed, why.
    pub fn end(self, state: &str, why: &str) -> Result<()> {
        let now = Time::now().utc_seconds();
        let id = &self.task.id;
        let noted = self.store.change(|all| {
            let Some(t) = all.iter_mut().find(|t| t.id == *id) else {
                return false;
            };
            t.state = state.into();
            t.end = Some(now);
            t.error = short(why);
            t.code = String::new();
            true
        });
        let _ = fs::remove_file(self.store.stop(id));
        let _ = fs::remove_file(self.store.live(id));
        noted
    }
}

/// An error in one line that is not too long for a page.
fn short(s: &str) -> String {
    let s = s.split_whitespace().collect::<Vec<_>>().join(" ");
    match s.char_indices().nth(500) {
        Some((end, _)) => format!("{}…", &s[..end]),
        None => s,
    }
}

#[cfg(test)]
mod tests {
    use std::fs::TryLockError;

    use tempfile::TempDir;

    use super::*;

    fn store() -> (TempDir, Store) {
        let dir = tempfile::tempdir().unwrap();
        let at = |name: &str| {
            let p = dir.path().join(name);
            fs::create_dir_all(&p).unwrap();
            p.to_str().unwrap().to_string()
        };
        let s = Store {
            dir: at("tasks"),
            live: at("live"),
        };
        (dir, s)
    }

    fn task(kind: &str) -> Task {
        Task {
            kind: kind.into(),
            can_stop: true,
            ..Task::default()
        }
    }

    #[test]
    fn run() {
        let (_dir, s) = store();
        s.run(task("scrub"), |_| {
            let l = s.read().unwrap();
            assert_eq!((l[0].state.as_str(), l[0].end.is_none()), (RUNNING, true));
            // Who looks at the history sees that the program is alive.
            let live = File::open(s.live(&l[0].id)).unwrap();
            assert!(matches!(
                live.try_lock_shared(),
                Err(TryLockError::WouldBlock)
            ));
            assert_eq!(live.metadata().unwrap().permissions().mode() & 0o777, 0o640);
            Ok(())
        })
        .unwrap();
        let err = s
            .run(task("scrub"), |_| Err(Error::new("a\n  b")))
            .unwrap_err();
        assert_eq!(err.to_string(), "a\n  b");
        let l = s.read().unwrap();
        assert_eq!((l[0].state.as_str(), l[0].end.is_some()), (OK, true));
        assert_eq!((l[1].state.as_str(), l[1].error.as_str()), (FAILED, "a b"));
        assert!(files::names(&s.live).is_empty());
        let mode = fs::metadata(s.path()).unwrap().permissions().mode();
        assert_eq!(mode & 0o777, 0o660);
        assert_eq!(files::names(&s.dir), ["lock", "tasks.json"]);
    }

    #[test]
    fn stop() {
        let (_dir, s) = store();
        let r = s.run(task("scrub"), |stop| {
            assert!(!stop());
            let id = s.read().unwrap()[0].id.clone();
            fs::write(s.stop(&id), "").unwrap();
            assert!(stop());
            Err(Error::of(Kind::Stopped, "stopped by a person"))
        });
        assert_eq!(r.unwrap_err().kind, Kind::Stopped);
        assert_eq!(s.read().unwrap()[0].state, STOPPED);
        assert!(files::names(&s.live).is_empty());

        let _ = s.run(task("scrub"), |_| Err(Error::of(Kind::Canceled, "x")));
        let l = s.read().unwrap();
        assert_eq!((l[1].state.as_str(), l[1].error.as_str()), (CUT, ""));
    }

    #[test]
    fn limits() {
        let (_dir, s) = store();
        let now = Time::now().utc_seconds();
        let all: Vec<_> = (0..MAX_COUNT + 5)
            .map(|i| Task {
                id: i.to_string(),
                start: if i == 7 {
                    now - MAX_AGE - Duration::from_secs(1)
                } else {
                    now
                },
                state: if i < 2 { RUNNING } else { OK }.into(),
                ..Task::default()
            })
            .collect();
        fs::write(s.path(), json::compact(&all).unwrap()).unwrap();
        let _ = s.begin(task("new")).unwrap();
        let l = s.read().unwrap();
        assert_eq!(l.len(), MAX_COUNT);
        assert_eq!((l[0].id.as_str(), l[1].id.as_str()), ("0", "1"));
        assert_eq!(l.last().unwrap().kind, "new");
        assert!(!l.iter().any(|t| t.id == "7"));
        assert_eq!(short(&"é".repeat(501)), "é".repeat(500) + "…");
    }

    #[test]
    fn links() {
        let (dir, s) = store();
        let secret = dir.path().join("secret");
        fs::write(&secret, "[]").unwrap();
        std::os::unix::fs::symlink(&secret, s.path()).unwrap();
        assert!(s.begin(task("x")).is_err());
        assert!(files::names(&s.live).is_empty());
    }

    #[test]
    fn without_a_place() {
        let s = Store {
            dir: "/nonexistent".into(),
            live: "/nonexistent".into(),
        };
        let mut done = false;
        s.run(task("x"), |_| {
            done = true;
            Ok(())
        })
        .unwrap();
        assert!(done);
    }

    #[test]
    fn damaged() {
        let (_dir, s) = store();
        fs::write(s.path(), "{").unwrap();
        s.run(task("x"), |_| Ok(())).unwrap();
        assert_eq!(s.read().unwrap().len(), 1);
    }

    /// What `alpha-admin` (Go) has written comes back byte for byte.
    #[test]
    fn same_bytes_as_go() {
        let go = r#"[{"id":"00aa11bb22cc33dd","kind":"backup","object":"a \u003cb\u003e \u0026 c","disk":"by-id/wwn-1","user":"anna","start":"2027-01-01T10:00:00Z","end":"2027-01-01T10:00:05Z","state":"failed","error":"x","code":"no_room","can_stop":true,"reboot":true,"boot":"b"},{"id":"00aa11bb22cc33de","kind":"scrub","start":"2027-01-01T10:00:00Z","state":"running"}]"#;
        let l: Vec<Task> = json::parse(go.as_bytes()).unwrap();
        assert_eq!(json::compact(&l).unwrap(), go);
    }
}
