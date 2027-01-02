// SPDX-License-Identifier: MPL-2.0

//! Media archives of disks of different sizes (DIST-023): how they are, and
//! going on with bringing files back. `alpha-admin` makes and changes them
//! (Go, `distro/admin/internal/archive`).

use std::{fmt, fs::File, io::Read};

use serde::Deserialize;

use crate::{
    error::{Error, Result},
    files, json,
    run::Runner,
    storage::valid_name,
    sys,
};

/// Where archives live; tests point them into a temporary folder.
pub struct Paths {
    /// `<name>.json`: which disks an archive has.
    pub conf: String,
    /// The disks are mounted in `<disks>/<name>/<slot>`.
    pub disks: String,
    /// The archive is `<media>/<name>`.
    pub media: String,
    /// What the last run said.
    pub state: String,
    /// Logs of runs.
    pub work: String,
    /// udev's links to filesystems.
    pub by_uuid: String,
    is_mount: fn(&str) -> bool,
}

impl Default for Paths {
    fn default() -> Self {
        Self {
            conf: "/etc/alpha/archive".into(),
            disks: "/var/srv/archive".into(),
            media: "/var/srv/media".into(),
            state: "/var/lib/kinolune-archive".into(),
            work: "/run/kinolune-archive".into(),
            by_uuid: "/dev/disk/by-uuid".into(),
            is_mount: |dir| sys::is_mount(dir.as_ref()),
        }
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Disk {
    slot: String,
    pub uuid: String,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Archive {
    pub name: String,
    title: String,
    pub disks: Vec<Disk>,
}

impl Archive {
    /// What people call it.
    pub fn label(&self) -> &str {
        if self.title.is_empty() {
            &self.name
        } else {
            &self.title
        }
    }
}

/// What the last runs said, as far as it is told outside.
#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct Last {
    /// So many files are gone or changed that the protection waits: the old
    /// ones can still be brought back.
    pub held: i64,
    /// Files that a check could not put right.
    broken: i64,
    /// Why the last run stopped.
    pub error: String,
    /// The slot whose files are being brought back.
    pub restore: String,
    /// Files that could not be brought back.
    pub lost: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    Down,
    Restoring,
    Degraded,
    Held,
    Failed,
    Protecting,
    Checking,
    Ok,
}

impl fmt::Display for State {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Down => "down",
            Self::Restoring => "rebuilding",
            Self::Degraded => "degraded",
            Self::Held => "held",
            Self::Failed => "failed",
            Self::Protecting => "protecting",
            Self::Checking => "checking",
            Self::Ok => "ok",
        })
    }
}

/// How an archive is doing.
#[derive(Debug)]
pub struct Status {
    pub state: State,
    /// A job runs in it.
    pub job: bool,
    pub last: Last,
}

impl Status {
    /// The archive or one of its disks is not there.
    pub fn is_broken(&self) -> bool {
        matches!(self.state, State::Degraded | State::Down)
    }
}

fn job_unit(name: &str) -> String {
    format!("kinolune-archive-{name}.service")
}

impl Paths {
    pub fn list(&self) -> Vec<Archive> {
        files::names(&self.conf)
            .iter()
            .filter(|n| n.ends_with(".json"))
            .filter_map(|n| files::text(&format!("{}/{n}", self.conf)))
            .filter_map(|text| json::parse::<Archive>(text.as_bytes()).ok())
            .filter(|a| valid_name(&a.name))
            .collect()
    }

    pub fn mount(&self, a: &Archive) -> String {
        format!("{}/{}", self.media, a.name)
    }

    fn has(&self, a: &Archive, d: &Disk) -> bool {
        let dir = format!("{}/{}/{}", self.disks, a.name, d.slot);
        files::exists(format!("{}/{}", self.by_uuid, d.uuid))
            && (self.is_mount)(&dir)
            && sys::room(dir.as_ref()).is_ok_and(|r| r.total > 0)
    }

    /// Looks at the disks and at the job.
    pub fn status(&self, run: &dyn Runner, a: &Archive) -> Status {
        let last = files::text(&format!("{}/{}.json", self.state, a.name));
        let last: Last = last
            .and_then(|t| json::parse(t.as_bytes()).ok())
            .unwrap_or_default();
        let show = ["show", "-P", "ActiveState,Environment", &job_unit(&a.name)];
        let unit = run.run("systemctl", &show).out;
        let job = unit.contains("activ") && !unit.contains("inactive");
        let state = if !(self.is_mount)(&self.mount(a)) {
            State::Down
        } else if !a.disks.iter().all(|d| self.has(a, d)) {
            State::Degraded
        } else if !last.restore.is_empty() {
            if job { State::Restoring } else { State::Failed }
        } else if job {
            if self.is_checking(a) {
                State::Checking
            } else {
                State::Protecting
            }
        } else if last.held > 0 {
            State::Held
        } else if !last.error.is_empty() || last.broken > 0 {
            State::Failed
        } else {
            State::Ok
        };
        Status { state, job, last }
    }

    /// The job compares files: the log of SnapRAID begins with its command.
    fn is_checking(&self, a: &Archive) -> bool {
        let mut head = Vec::new();
        let log = File::open(format!("{}/{}.log", self.work, a.name));
        let _ = log.and_then(|f| f.take(4096).read_to_end(&mut head));
        let head = String::from_utf8_lossy(&head);
        head.lines().find_map(|l| l.strip_prefix("command:")) == Some("scrub")
    }
}

/// Goes on with bringing files back, in a unit of its own.
pub fn restore(run: &dyn Runner, a: &Archive) -> Result<()> {
    let (name, unit) = (&a.name, job_unit(&a.name));
    run.run("systemctl", &["reset-failed", &unit]);
    let args = [
        &format!("--unit={unit}"),
        "--collect",
        "--service-type=exec",
        "--setenv=ARCHIVE_JOB=restore",
        "--property=Nice=10",
        "--property=IOSchedulingClass=idle",
        &format!("--description=Kinolune OS: the archive {name} (restore)"),
        "/usr/libexec/alpha/alpha-admin-priv",
        "archive-restore",
        name,
    ];
    let started = run.run("systemd-run", &args).ok();
    started.map_err(|_| Error::new("the pool cannot be changed: archive_busy"))?;
    Ok(())
}

#[cfg(test)]
pub mod tests {
    use std::fs;

    use tempfile::TempDir;

    use super::*;
    use crate::run::tests::Fake;

    /// An archive of two disks that are all there.
    pub fn paths() -> (TempDir, Paths) {
        let dir = tempfile::tempdir().unwrap();
        let at = |name: &str| {
            let path = dir.path().join(name);
            fs::create_dir_all(&path).unwrap();
            path.to_str().unwrap().to_string()
        };
        let p = Paths {
            conf: at("conf"),
            disks: at("disks"),
            media: at("media"),
            state: at("state"),
            work: at("work"),
            by_uuid: at("by-uuid"),
            is_mount: |dir| files::exists(dir),
        };
        at("disks/films/d1");
        at("disks/films/parity");
        at("media/films");
        for uuid in ["aaaa", "bbbb"] {
            fs::write(format!("{}/{uuid}", p.by_uuid), "").unwrap();
        }
        let spec = r#"{"name":"films","title":"Кино","disks":[{"slot":"d1","uuid":"aaaa","size":1},{"slot":"parity","uuid":"bbbb","size":1}]}"#;
        fs::write(format!("{}/films.json", p.conf), spec).unwrap();
        fs::write(format!("{}/bad.json", p.conf), r#"{"name":"../x"}"#).unwrap();
        fs::write(format!("{}/torn.json", p.conf), "{").unwrap();
        (dir, p)
    }

    #[test]
    fn states() {
        let (_dir, p) = paths();
        let all = p.list();
        assert_eq!((all.len(), all[0].label()), (1, "Кино"));
        let a = &all[0];
        let run = Fake::new(&[("systemctl show", "inactive\n\n")]);
        let state = || p.status(&run, a).state;
        let last = |text: &str| fs::write(format!("{}/films.json", p.state), text).unwrap();
        assert_eq!(state(), State::Ok);
        last(r#"{"last_sync":"2027-01-01T03:00:00Z","held":7}"#);
        assert_eq!((state(), p.status(&run, a).last.held), (State::Held, 7));
        last(r#"{"error":"no","lost":2}"#);
        assert_eq!(state(), State::Failed);
        last(r#"{"restore":"d1"}"#);
        assert_eq!(state(), State::Failed);

        run.say("systemctl show", "activating\nARCHIVE_JOB=nightly\n");
        assert_eq!((state(), p.status(&run, a).job), (State::Restoring, true));
        last("{}");
        assert_eq!(state(), State::Protecting);
        let log = "version:15.0\ncommand:scrub\nrun:begin:0:960:960\nrun:pos:479:480:125829120:52::::1::\n";
        fs::write(format!("{}/films.log", p.work), log).unwrap();
        assert_eq!(state(), State::Checking);

        fs::remove_file(format!("{}/aaaa", p.by_uuid)).unwrap();
        assert_eq!(
            (state(), p.status(&run, a).is_broken()),
            (State::Degraded, true)
        );
        fs::remove_dir(format!("{}/films", p.media)).unwrap();
        assert_eq!(state(), State::Down);
    }

    #[test]
    fn goes_on_with_a_restore() {
        let (_dir, p) = paths();
        let (a, run) = (&p.list()[0], Fake::default());
        restore(&run, a).unwrap();
        assert_eq!(run.count("--setenv=ARCHIVE_JOB=restore"), 1);
        assert_eq!(run.count("alpha-admin-priv archive-restore films"), 1);
        run.fail("systemd-run");
        let err = restore(&run, a).unwrap_err().to_string();
        assert_eq!(err, "the pool cannot be changed: archive_busy");
    }
}
