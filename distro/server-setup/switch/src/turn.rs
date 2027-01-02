// SPDX-License-Identifier: MPL-2.0

//! Turning the server on and off. What was begun is written down first, so
//! that a power cut in the middle is finished at the next start and never
//! leaves half a server behind.

use crate::people::{self, Person};
use crate::run::Run;
use crate::settings::{self, Settings};
use crate::status::{self, MAIN};
use crate::{Failure, Paths, TARGET, folders};
use rustix::fs::{FlockOperation, flock};
use std::fs::{self, File, OpenOptions};
use std::io::ErrorKind;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::thread::sleep;
use std::time::{Duration, Instant};

/// Ports the server listens on. 80 leads to 443.
const PORTS: [u16; 4] = [80, 443, 445, 8487];

/// What the firewall lets in, and only while the server is on. mDNS is open on
/// Desktop anyway.
const SERVICES: [&str; 3] = ["http", "https", "ws-discovery"];
const OPEN_PORTS: [&str; 2] = ["445/tcp", "8487/tcp"];

/// The web control can turn SSH on, and nothing else here can turn it off.
const SSH: &str = "sshd.service";

/// Services the sockets and timers of the server start: not in the target, and
/// to be stopped with it.
const CHILDREN: [&str; 11] = [
    "alpha-admin-*@*",
    "alpha-media-auth@*",
    "alpha-backup@*",
    "alpha-restore@*",
    "alpha-backup*.service",
    "alpha-scrub.service",
    "alpha-snapshots.service",
    "alpha-space-check.service",
    "alpha-pool-health.service",
    "kinolune-archive*.service",
    "kinolune-notify.service",
];

pub struct Switch<'a> {
    pub paths: &'a Paths,
    pub run: &'a dyn Run,
    /// Whether something on this computer answers at the port.
    pub answers: &'a dyn Fn(u16) -> bool,
    /// How long the server may take to come up.
    pub patience: Duration,
    /// Who asked, when it was not root at the shell.
    pub caller: Option<u32>,
}

impl Switch<'_> {
    /// One at a time; the window of somebody else may be doing the same.
    fn lock(&self) -> Result<File, Failure> {
        let f = OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .mode(0o644)
            .open(&self.paths.lock)?;
        flock(&f, FlockOperation::NonBlockingLockExclusive)
            .map_err(|_| Failure::new("busy", "another change is under way"))?;
        Ok(f)
    }

    fn people(&self) -> Vec<Person> {
        people::all(self.paths)
    }

    fn is_on(&self) -> Result<bool, Failure> {
        Ok(status::active(self.run, &[TARGET])?[0] == "active")
    }

    /// Turns the server on with these folders besides those it has.
    pub fn on(&self, more: &[(PathBuf, String)]) -> Result<(), Failure> {
        let _lock = self.lock()?;
        if people::admins(self.paths).is_empty() {
            return Err(Failure::new("no_admin", "nobody is an administrator"));
        }
        let was_on = self.is_on()?;
        if !was_on {
            let taken: Vec<String> = PORTS
                .iter()
                .filter(|p| listens(self.paths, **p))
                .map(u16::to_string)
                .collect();
            if !taken.is_empty() {
                return Err(Failure::new("port_busy", taken.join(", ")));
            }
        }
        // All the folders or none, before anything starts.
        let mut s = Settings::load(self.paths)?;
        for (path, content) in more {
            match folders::choose(
                self.paths,
                &self.people(),
                &s.folders,
                path,
                content,
                self.caller,
            ) {
                Ok(f) => s.folders.push(f),
                Err(e) if e.code == "folder_twice" => {}
                Err(e) => return Err(e),
            }
        }
        // Not after a turning on that was cut off: SSH may be of the web control by then.
        if !was_on && !self.paths.pending.exists() {
            s.ssh_before = self.ssh_is_enabled()?;
        }
        s.save(self.paths)?;
        settings::write(&self.paths.pending, b"on")?;
        self.start()
    }

    /// Everything from the written intent on; does no harm a second time.
    fn start(&self) -> Result<(), Failure> {
        let up = self
            .run
            .run("systemctl", &["start", TARGET])
            .and_then(|_| self.wait())
            .and_then(|()| self.firewall(true))
            // Last: what does not work is not started at every boot.
            .and_then(|()| self.run.run("systemctl", &["enable", TARGET]));
        match up {
            Ok(_) => self.done(),
            Err(e) => {
                // Half a server is worse than none. If this is cut off too, the
                // next start turns it off and does not try again.
                if let Err(also) =
                    settings::write(&self.paths.pending, b"off").and_then(|()| self.stop())
                {
                    eprintln!("turning it off again: {also}");
                }
                Err(e)
            }
        }
    }

    /// Waits until the main parts work and answer.
    fn wait(&self) -> Result<(), Failure> {
        let until = Instant::now() + self.patience;
        loop {
            let states = status::active(self.run, &MAIN)?;
            let silent: Vec<u16> = [443, 445, 8487]
                .into_iter()
                .filter(|p| !(self.answers)(*p))
                .collect();
            if silent.is_empty() && states.iter().all(|s| s == "active") {
                return Ok(());
            }
            let failed: Vec<&str> = MAIN
                .iter()
                .zip(&states)
                .filter(|(_, s)| *s == "failed")
                .map(|(u, _)| *u)
                .collect();
            if !failed.is_empty() {
                return Err(Failure::new("did_not_start", failed.join(", ")));
            }
            if Instant::now() >= until {
                return Err(Failure::new(
                    "did_not_start",
                    format!("no answer at {silent:?}"),
                ));
            }
            sleep(Duration::from_millis(500));
        }
    }

    pub fn off(&self) -> Result<(), Failure> {
        let _lock = self.lock()?;
        settings::write(&self.paths.pending, b"off")?;
        self.stop()
    }

    /// Every step is tried, whatever became of the one before it.
    fn stop(&self) -> Result<(), Failure> {
        // Settings that cannot be read say nothing about SSH: it stays as it is.
        let ssh = !Settings::load(self.paths).unwrap_or_default().ssh_before;
        let steps = [
            self.firewall(false),
            if ssh { self.ssh_off() } else { Ok(()) },
            self.run.run("systemctl", &["disable", TARGET]).map(drop),
            self.stop_units(),
            self.unmount(),
        ];
        for s in steps {
            s?;
        }
        self.done()
    }

    fn ssh_is_enabled(&self) -> Result<bool, Failure> {
        let state = self.run.run(
            "systemctl",
            &["show", "--property=UnitFileState", "--value", SSH],
        )?;
        Ok(state.trim() == "enabled")
    }

    /// The server is off, and with it the only page that shows and closes SSH.
    fn ssh_off(&self) -> Result<(), Failure> {
        let wall = self.rules(false, &["ssh"], &[]);
        self.run
            .run("systemctl", &["disable", "--now", SSH])
            .map(drop)
            .and(wall)
    }

    fn stop_units(&self) -> Result<(), Failure> {
        let wants = self.run.run(
            "systemctl",
            &["show", "--property=Wants", "--value", TARGET],
        )?;
        let mut units: Vec<String> = vec![TARGET.into()];
        units.extend(wants.split_whitespace().map(str::to_string));
        // Sockets first: a phone that asks now must not wake a helper again.
        let sockets: Vec<&str> = units
            .iter()
            .map(String::as_str)
            .filter(|u| {
                [".socket", ".timer", ".path"]
                    .iter()
                    .any(|end| u.ends_with(end))
            })
            .collect();
        if !sockets.is_empty() {
            self.systemctl("stop", &sockets)?;
        }
        self.systemctl(
            "stop",
            &units.iter().map(String::as_str).collect::<Vec<_>>(),
        )?;
        let mut args = vec!["list-units", "--all", "--plain", "--no-legend"];
        args.extend(CHILDREN);
        let list = self.run.run("systemctl", &args)?;
        let children: Vec<&str> = list
            .lines()
            .filter_map(|l| l.split_whitespace().next())
            .collect();
        if !children.is_empty() {
            self.systemctl("stop", &children)?;
        }
        // Off is off, not "off and something failed".
        let all: Vec<&str> = units.iter().map(String::as_str).chain(children).collect();
        let _ = self.systemctl("reset-failed", &all);
        Ok(())
    }

    fn systemctl(&self, verb: &str, units: &[&str]) -> Result<(), Failure> {
        let mut args = vec![verb];
        args.extend(units);
        self.run.run("systemctl", &args).map(drop)
    }

    /// Opens or closes the server in the zone this computer uses, now and for
    /// later starts.
    fn firewall(&self, open: bool) -> Result<(), Failure> {
        self.rules(open, &SERVICES, &OPEN_PORTS)
    }

    fn rules(&self, open: bool, services: &[&str], ports: &[&str]) -> Result<(), Failure> {
        let verb = if open { "add" } else { "remove" };
        // firewall-cmd takes services or ports, not both at once.
        let args = |service: &str| {
            let of = |kind: &str, names: &[&str]| -> Vec<String> {
                names.iter().map(|n| format!("--{kind}={n}")).collect()
            };
            [of(service, services), of(&format!("{verb}-port"), ports)]
                .into_iter()
                .filter(|a| !a.is_empty())
        };
        let call = |program, first: &[&str], rules: Vec<String>| {
            let rules = rules.iter().map(String::as_str);
            let all: Vec<&str> = first.iter().copied().chain(rules).collect();
            self.run.run(program, &all).map(drop)
        };
        if status::active(self.run, &["firewalld.service"])?[0] == "active" {
            for first in [&[][..], &["--permanent"]] {
                for rules in args(&format!("{verb}-service")) {
                    call("firewall-cmd", first, rules)?;
                }
            }
        } else {
            // Its --remove-service means something else.
            let service = if open {
                "add-service"
            } else {
                "remove-service-from-zone"
            };
            for rules in args(service) {
                call("firewall-offline-cmd", &[], rules)?;
            }
        }
        Ok(())
    }

    fn done(&self) -> Result<(), Failure> {
        match fs::remove_file(&self.paths.pending) {
            Err(e) if e.kind() != ErrorKind::NotFound => Err(e.into()),
            _ => Ok(()),
        }
    }

    /// After a power cut: does the rest of what was begun.
    pub fn finish(&self) -> Result<(), Failure> {
        let _lock = self.lock()?;
        match fs::read_to_string(&self.paths.pending) {
            Err(e) if e.kind() == ErrorKind::NotFound => Ok(()),
            Err(e) => Err(e.into()),
            Ok(s) if s.trim() == "on" => self.start(),
            Ok(_) => self.stop(),
        }
    }

    /// Of kinolune-server-folders.service. A folder that is away does not keep
    /// the server from starting.
    pub fn mount(&self) -> Result<(), Failure> {
        for e in folders::mount_all(self.paths, &self.people(), &Settings::load(self.paths)?) {
            eprintln!("{e}");
        }
        Ok(())
    }

    pub fn unmount(&self) -> Result<(), Failure> {
        let mut first = Ok(());
        for f in &Settings::load(self.paths)?.folders {
            if let Err(e) = folders::unmount(self.paths, f) {
                eprintln!("{}: {e}", f.name);
                if first.is_ok() {
                    first = Err(e);
                }
            }
        }
        first
    }

    pub fn add(&self, path: &Path, content: &str) -> Result<(), Failure> {
        let _lock = self.lock()?;
        let mut s = Settings::load(self.paths)?;
        let people = self.people();
        let f = folders::choose(self.paths, &people, &s.folders, path, content, self.caller)?;
        // Mounted first: the web control makes a library as soon as it is in
        // the settings.
        if self.is_on()? {
            folders::mount(self.paths, &people, &f)?;
        }
        s.folders.push(f);
        s.save(self.paths)
    }

    /// Takes the folder away from the server. The files stay.
    pub fn remove(&self, name: &str) -> Result<(), Failure> {
        let _lock = self.lock()?;
        let mut s = Settings::load(self.paths)?;
        let i = s
            .folders
            .iter()
            .position(|f| f.name == name)
            .ok_or_else(|| Failure::new("folder_missing", name))?;
        let f = s.folders.remove(i);
        folders::unmount(self.paths, &f)?;
        s.save(self.paths)
    }

    pub fn awake(&self, yes: bool) -> Result<(), Failure> {
        let _lock = self.lock()?;
        let mut s = Settings::load(self.paths)?;
        s.keep_awake = yes;
        s.save(self.paths)?;
        if self.is_on()? {
            self.systemctl("restart", &["kinolune-server-awake.service"])?;
        }
        Ok(())
    }
}

/// Whether anything listens on the port, on any address, from /proc/net.
fn listens(paths: &Paths, port: u16) -> bool {
    let end = format!(":{port:04X}");
    ["net/tcp", "net/tcp6"].iter().any(|f| {
        fs::read_to_string(paths.proc.join(f))
            .unwrap_or_default()
            .lines()
            .skip(1)
            .any(|l| {
                let w: Vec<&str> = l.split_whitespace().collect();
                w.len() > 3 && w[1].ends_with(&end) && w[3] == "0A"
            })
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::run::tests::{Fake, folder};
    use std::cell::Cell;
    use std::os::unix::fs::MetadataExt;

    fn computer(name: &str) -> (Paths, PathBuf) {
        let dir = folder(name);
        let paths = Paths::below(&dir);
        let home = dir.join("anna");
        fs::create_dir_all(home.join("Видео")).unwrap();
        let uid = fs::metadata(&home).unwrap().uid();
        fs::write(
            &paths.passwd,
            format!("anna:x:{uid}:{uid}::{}:/bin/bash\n", home.display()),
        )
        .unwrap();
        fs::write(&paths.group, "wheel:x:10:anna\n").unwrap();
        fs::create_dir_all(paths.proc.join("net")).unwrap();
        (paths, home)
    }

    /// A systemd where the target is on or off and everything works.
    fn answer(on: &Cell<bool>, line: &str) -> Result<String, Failure> {
        if line.contains("ActiveState") {
            let n = line.split_whitespace().skip(4).count();
            let firewall = line.ends_with("firewalld.service");
            return Ok(if on.get() || firewall {
                "active\n\n"
            } else {
                "inactive\n\n"
            }
            .repeat(n));
        }
        if line.contains("Wants") {
            return Ok("alpha-media.service alpha-admin-auth.socket smb.service\n".into());
        }
        if line.contains("list-units") {
            return Ok("alpha-admin-auth@1-2.service loaded active running x\n".into());
        }
        if line.starts_with("systemctl start") {
            on.set(true);
        }
        Ok(String::new())
    }

    #[test]
    fn on_and_off() {
        let (paths, home) = computer("turn");
        let on = Cell::new(false);
        let fake = Fake::new(|l: &str| answer(&on, l));
        let s = Switch {
            paths: &paths,
            run: &fake,
            answers: &|_| true,
            patience: Duration::ZERO,
            caller: None,
        };
        s.on(&[(home.join("Видео"), "video".into())]).unwrap();
        assert_eq!(Settings::load(&paths).unwrap().folders[0].name, "Видео");
        assert!(!paths.pending.exists());
        let did = |fake: &Fake<_>| -> Vec<String> {
            fake.asked
                .borrow_mut()
                .drain(..)
                .filter(|l| !l.contains("ActiveState"))
                .collect()
        };
        let wall = |verb: &str| {
            let services = format!(
                "--{verb}-service=http --{verb}-service=https --{verb}-service=ws-discovery"
            );
            let ports = format!("--{verb}-port=445/tcp --{verb}-port=8487/tcp");
            [
                format!("firewall-cmd {services}"),
                format!("firewall-cmd {ports}"),
                format!("firewall-cmd --permanent {services}"),
                format!("firewall-cmd --permanent {ports}"),
            ]
        };
        assert_eq!(
            did(&fake),
            [
                &["systemctl show --property=UnitFileState --value sshd.service".to_string()][..],
                &["systemctl start kinolune-server.target".to_string()],
                &wall("add")[..],
                &["systemctl enable kinolune-server.target".into()],
            ]
            .concat()
        );
        s.off().unwrap();
        assert_eq!(
            did(&fake),
            [&wall("remove")[..], &[
                // It was not on before, so the web control turned it on, if anybody.
                "firewall-cmd --remove-service=ssh".into(),
                "firewall-cmd --permanent --remove-service=ssh".into(),
                "systemctl disable --now sshd.service".into(),
                "systemctl disable kinolune-server.target".into(),
                "systemctl show --property=Wants --value kinolune-server.target".into(),
                "systemctl stop alpha-admin-auth.socket".into(),
                "systemctl stop kinolune-server.target alpha-media.service alpha-admin-auth.socket smb.service".into(),
                format!("systemctl list-units --all --plain --no-legend {}", CHILDREN.join(" ")),
                "systemctl stop alpha-admin-auth@1-2.service".into(),
                "systemctl reset-failed kinolune-server.target alpha-media.service alpha-admin-auth.socket smb.service alpha-admin-auth@1-2.service".into(),
            ]].concat()
        );
        assert!(!paths.pending.exists());
        // The folder is remembered for the next time.
        assert_eq!(Settings::load(&paths).unwrap().folders.len(), 1);
        s.remove("Видео").unwrap();
        assert!(Settings::load(&paths).unwrap().folders.is_empty());
        assert!(home.join("Видео").exists());
    }

    #[test]
    fn what_does_not_start_is_turned_off_again() {
        let (paths, _) = computer("fails");
        let on = Cell::new(false);
        let fake = Fake::new(|l: &str| answer(&on, l));
        let s = Switch {
            paths: &paths,
            run: &fake,
            answers: &|p| p != 8487,
            patience: Duration::ZERO,
            caller: None,
        };
        assert_eq!(s.on(&[]).unwrap_err().code, "did_not_start");
        let asked = fake.asked.borrow().join("\n");
        assert!(
            !asked.contains("--add") && !asked.contains("enable k"),
            "{asked}"
        );
        assert!(
            asked.contains("--remove-service=http ")
                && asked.contains("stop kinolune-server.target")
        );
        assert!(!paths.pending.exists());
    }

    #[test]
    fn ssh_that_was_on_before_stays_on() {
        let (paths, _) = computer("ssh");
        let on = Cell::new(false);
        let fake = Fake::new(|l: &str| {
            if l.contains("UnitFileState") {
                return Ok("enabled\n".into());
            }
            answer(&on, l)
        });
        let s = Switch {
            paths: &paths,
            run: &fake,
            answers: &|_| true,
            patience: Duration::ZERO,
            caller: None,
        };
        s.on(&[]).unwrap();
        s.off().unwrap();
        let asked = fake.asked.borrow().join("\n");
        assert!(
            !asked.contains("=ssh") && !asked.contains("disable --now"),
            "{asked}"
        );
    }

    #[test]
    fn a_failed_start_is_not_tried_again_after_a_power_cut() {
        let (paths, _) = computer("fails-twice");
        let on = Cell::new(false);
        let fake = Fake::new(|l: &str| {
            if l.starts_with("systemctl stop") {
                return Err(Failure::new("failed", "the power went out"));
            }
            answer(&on, l)
        });
        let s = Switch {
            paths: &paths,
            run: &fake,
            answers: &|_| false,
            patience: Duration::ZERO,
            caller: None,
        };
        assert_eq!(s.on(&[]).unwrap_err().code, "did_not_start");
        assert_eq!(fs::read_to_string(&paths.pending).unwrap(), "off");
    }

    #[test]
    fn refused_before_anything_is_done() {
        let (paths, home) = computer("refused");
        let on = Cell::new(false);
        let fake = Fake::new(|l: &str| answer(&on, l));
        let s = Switch {
            paths: &paths,
            run: &fake,
            answers: &|_| true,
            patience: Duration::ZERO,
            caller: None,
        };
        let head = "  sl  local_address rem_address   st\n";
        fs::write(paths.proc.join("net/tcp6"), format!("{head}   0: 00000000000000000000000000000000:0050 00000000000000000000000000000000:0000 0A 0\n")).unwrap();
        let e = s.on(&[]).unwrap_err();
        assert_eq!((e.code, e.detail.as_str()), ("port_busy", "80"));
        // A connection to a web site is nobody's server.
        fs::write(
            paths.proc.join("net/tcp6"),
            format!("{head}   0: 0:01BB 0:C350 01 0\n"),
        )
        .unwrap();
        assert_eq!(
            s.on(&[(home.join("none"), "video".into())])
                .unwrap_err()
                .code,
            "folder_missing"
        );
        let held = s.lock().unwrap();
        assert_eq!(s.on(&[]).unwrap_err().code, "busy");
        drop(held);
        fs::write(&paths.group, "wheel:x:10:\n").unwrap();
        assert_eq!(s.on(&[]).unwrap_err().code, "no_admin");
        assert!(!on.get() && !paths.pending.exists() && !paths.settings.exists());
    }

    #[test]
    fn a_power_cut_is_finished() {
        let (paths, _) = computer("cut");
        let on = Cell::new(false);
        let fake = Fake::new(|l: &str| answer(&on, l));
        let s = Switch {
            paths: &paths,
            run: &fake,
            answers: &|_| true,
            patience: Duration::ZERO,
            caller: None,
        };
        s.finish().unwrap();
        assert!(fake.asked.borrow().is_empty());
        fs::write(&paths.pending, "on").unwrap();
        s.finish().unwrap();
        assert!(on.get() && !paths.pending.exists());
        fs::write(&paths.pending, "off").unwrap();
        s.finish().unwrap();
        assert!(
            fake.asked
                .borrow()
                .join("\n")
                .contains("--remove-port=8487/tcp")
        );
        assert!(!paths.pending.exists());
    }
}
