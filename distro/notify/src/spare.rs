// SPDX-License-Identifier: MPL-2.0

//! Repairing by itself (DIST-070): a disk that waits takes the place of one
//! that is gone.

use std::{
    collections::{BTreeMap, HashMap},
    fs,
    time::{Duration, SystemTime},
};

use serde::{Deserialize, Serialize};

use crate::{
    archive,
    error::{Error, Errors, Result, said},
    files::{self, Temp},
    json::{self, is_default},
    log,
    notify::{self, CRITICAL, Notice, WARNING},
    storage::{Ctx, Disk, Health, MemberState, Pool, State, check_disk, physical, replace, status},
    tasks::{self, Task},
};

/// A disk that is only late, or whose cable was touched, comes back.
const WAIT: Duration = Duration::from_secs(10 * 60);

pub struct Repair<'a> {
    pub ctx: Ctx<'a>,
    pub archives: &'a archive::Paths,
    pub notices: &'a notify::Store,
    pub tasks: &'a tasks::Store,
    /// What a person has set for disks.
    pub settings: String,
    /// Held while they are changed; `alpha-admin-priv` takes it too.
    pub lock: String,
    /// udev's links to disks.
    pub links: String,
    /// `<id>.json` of every backup.
    pub backups: String,
}

/// `disks.json`; `alpha-admin` reads and writes it too.
#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
struct Settings {
    /// The number a person gave to a socket.
    #[serde(skip_serializing_if = "is_default")]
    bays: BTreeMap<String, i64>,
    /// Disks that take the place of a broken one, by their links.
    #[serde(skip_serializing_if = "is_default")]
    spares: Vec<String>,
}

fn load(path: &str) -> Result<Settings> {
    match files::read(path)? {
        Some(data) => json::parse(&data),
        None => Ok(Settings::default()),
    }
}

impl Repair<'_> {
    /// It is asked every five minutes, with the health of the pools.
    pub fn run(&self) -> Result<()> {
        if load(&self.settings)?.spares.is_empty() {
            return Ok(());
        }
        // One change to disks at a time.
        let work = &self.ctx.paths.work;
        files::make_dir(work, 0o700)?;
        let _lock = files::lock(&format!("{work}/storage.lock"), 0o600, false)?;
        let mut errs = Errors::default();
        for pool in self.ctx.paths.list() {
            let h = physical(self.ctx.paths, status(self.ctx, &pool));
            let mark = format!("{work}/broken-{}", pool.name);
            let lost = h
                .members
                .iter()
                .any(|m| matches!(m.state, MemberState::Failed | MemberState::Missing));
            if h.state != State::Degraded || h.one_copy || !lost {
                let _ = fs::remove_file(&mark);
                continue;
            }
            let Ok(since) = fs::metadata(&mark).and_then(|m| m.modified()) else {
                errs.add(files::write(&mark, b"", 0o600));
                continue;
            };
            if SystemTime::now().duration_since(since).unwrap_or_default() < WAIT {
                continue;
            }
            let (used, done) = match self.use_spare(&pool, &h) {
                Ok(used) => (used, Ok(())),
                Err((used, e)) => (used, Err(e)),
            };
            errs.add(done);
            if used {
                let _ = fs::remove_file(&mark);
                break; // the rest in five minutes
            }
        }
        errs.done()
    }

    /// Tells, also with an error, whether a disk was taken.
    fn use_spare(&self, pool: &Pool, h: &Health) -> Result<bool, (bool, Error)> {
        // As big as the smallest that is left: those were enough for the pool.
        let left = h.members.iter().filter(|m| m.state != MemberState::Missing);
        let sizes = left
            .filter(|m| !m.device.is_empty())
            .map(|m| self.size(&m.device));
        let need = sizes.filter(|n| *n > 0).min();
        let waiting = load(&self.settings).map_err(|e| (false, e))?.spares;
        let Some(need) = need else {
            return Ok(false);
        };
        let mut best: Option<(String, Disk)> = None;
        for name in waiting {
            let Ok(dev) = self.device(&name) else {
                continue; // not here now
            };
            match self.free(&dev) {
                Err(e) => log::warn(
                    "the spare disk is in use",
                    &[("disk", name.into()), log::err(&e)],
                ),
                Ok(d) => {
                    if d.size >= need && best.as_ref().is_none_or(|(_, b)| d.size < b.size) {
                        best = Some((name, d));
                    }
                }
            }
        }
        let Some((name, disk)) = best else {
            return Ok(false);
        };
        let title = self.title(&disk.path);
        log::info(
            "a spare disk takes the place of a broken one",
            &[
                ("pool", pool.name.as_str().into()),
                ("disk", name.as_str().into()),
            ],
        );
        let task = Task {
            kind: "pool_replace".into(),
            object: pool.label().into(),
            ..Task::default()
        };
        let task = self.tasks.begin(task).ok();
        // Only once, whatever comes of it: the next try is for a person.
        self.forget(&name).map_err(|e| (false, e))?;
        let done = replace(self.ctx, pool, &disk.path);
        let (code, level, state, why) = match &done {
            Ok(()) => ("spare_used", WARNING, tasks::OK, String::new()),
            Err(e) => ("spare_failed", CRITICAL, tasks::FAILED, e.to_string()),
        };
        let params = [("pool", pool.label()), ("disk", &title)];
        let key = format!("spare:{}", pool.name);
        if let Err(e) = self.notices.raise(Notice::new(key, code, level, &params)) {
            log::error("notice", &[log::err(&e)]);
        }
        if let Some(task) = task {
            let _ = task.end(state, &why);
        }
        done.map(|()| true).map_err(|e| (true, e))
    }

    /// The disk does not wait any more.
    fn forget(&self, name: &str) -> Result<()> {
        files::make_dir(files::dir(&self.lock), 0o755)?;
        let _lock = files::lock(&self.lock, 0o600, true)?;
        let mut s = load(&self.settings)?;
        s.spares.retain(|x| x != name);
        let (dir, base) = (files::dir(&self.settings), files::base(&self.settings));
        files::make_dir(dir, 0o755)?;
        let data = json::compact(&s)?;
        Temp::new(dir, &format!(".{base}."))?.put(&self.settings, data.as_bytes(), 0o644, true)
    }

    /// The device of a disk that was named for long: sdb may be another one
    /// after a start.
    fn device(&self, name: &str) -> Result<String> {
        let dev = name.strip_prefix("/dev/").unwrap_or_default();
        if (1..=32).contains(&dev.len())
            && dev
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
        {
            return Ok(name.into());
        }
        match name.split_once('/') {
            Some(("by-id" | "by-path", link)) if !link.contains('/') && link != ".." => {
                Ok(files::real(&format!("{}/{name}", self.links))?)
            }
            _ => Err(Error::new("no name of a disk")),
        }
    }

    /// Checks that nothing of the disk is in use and that it is empty.
    fn free(&self, dev: &str) -> Result<Disk> {
        let mut taken = HashMap::new();
        for pool in self.ctx.paths.list() {
            taken.insert(pool.uuid, "belongs to a pool".to_string());
        }
        for d in self.archives.list().into_iter().flat_map(|a| a.disks) {
            taken.insert(d.uuid, "belongs to an archive".into());
        }
        taken.extend(self.backup_disks());
        let conflict = |e: Error| e.after("conflict");
        let disk = check_disk(self.ctx, dev, &taken).map_err(conflict)?;
        if disk.copies {
            let why = format!("{} holds backup copies of Kinolune", disk.path);
            return Err(conflict(Error::new(why)));
        }
        let look = ["-n", "-l", "-o", "TYPE,FSTYPE,PTTYPE", dev];
        match self.ctx.run.run("lsblk", &look).ok() {
            Ok(out) if out.trim() == "disk" => Ok(disk),
            _ => Err(Error::new("somebody has put something on it")),
        }
    }

    /// The disk of a backup is not mounted between copies and looks free.
    fn backup_disks(&self) -> HashMap<String, String> {
        #[derive(Default, Deserialize)]
        #[serde(default)]
        struct Target {
            name: String,
            disk: String,
        }
        let mut out = HashMap::new();
        for file in files::names(&self.backups) {
            let Some(id) = file.strip_suffix(".json") else {
                continue;
            };
            let path = format!("{}/{file}", self.backups);
            let word = id.len() == 10
                && id
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit());
            let target = match fs::read(&path) {
                _ if !word => Err(Error::new("invalid request: bad id")),
                Ok(data) => json::parse::<Target>(&data),
                Err(e) => Err(Error::new(said(&e))),
            };
            match target {
                Err(e) => log::error("target unreadable", &[("file", path.into()), log::err(&e)]),
                Ok(t) if t.disk.is_empty() => {}
                Ok(t) => {
                    let why = format!(
                        "holds the copies of backup {:?}: remove the backup from the list first",
                        t.name
                    );
                    out.insert(t.disk, why);
                }
            }
        }
        out
    }

    fn lsblk<T: Default + for<'d> Deserialize<'d>>(&self, args: &[&str]) -> Option<T> {
        #[derive(Default, Deserialize)]
        struct Answer<T> {
            blockdevices: Vec<T>,
        }
        let out = self.ctx.run.run("lsblk", args).ok().ok()?;
        let mut answer: Answer<T> = json::parse(out.as_bytes()).ok()?;
        answer
            .blockdevices
            .pop()
            .filter(|_| answer.blockdevices.is_empty())
    }

    /// 0: not known.
    fn size(&self, dev: &str) -> u64 {
        #[derive(Default, Deserialize)]
        struct Size {
            size: u64,
        }
        let found: Option<Size> = self.lsblk(&["-J", "-b", "-d", "-o", "SIZE", dev]);
        found.map_or(0, |d| d.size)
    }

    /// What a person finds printed on the disk.
    fn title(&self, dev: &str) -> String {
        #[derive(Default, Deserialize)]
        #[serde(default)]
        struct Label {
            model: String,
            serial: String,
        }
        let found = self.lsblk(&["-J", "-d", "-o", "MODEL,SERIAL,TYPE", dev]);
        let d: Label = found.unwrap_or_default();
        let mut name = d.model.trim().to_string();
        let serial = d.serial.trim();
        if !serial.is_empty() {
            let end = serial.ceil_char_boundary(serial.len().saturating_sub(4));
            name += &format!(" …{}", &serial[end..]);
        }
        if name.is_empty() {
            files::base(dev).into()
        } else {
            name
        }
    }
}

#[cfg(test)]
mod tests {
    use std::os::unix::fs::{PermissionsExt, symlink};

    use super::*;
    use crate::{run::tests::Fake, storage::tests::paths};

    const LOST: &str = "Label: 'kinolune-mirror'  uuid: abc
	Total devices 2 FS bytes used 1.00MiB
	devid    1 size 8.00GiB used 1.53GiB path /dev/full
	devid    2 size 8.00GiB used 1.53GiB path <missing disk> MISSING
";

    /// The spare disk waits ten minutes, and is not taken when it is too small
    /// or has anything on it.
    #[test]
    fn waits() {
        let (dir, p) = paths();
        let (_archives, archives) = archive::tests::paths();
        p.add_pool("mirror", "abc", "btrfs raid1/raid1", "");
        let at = |name: &str| dir.path().join(name).to_str().unwrap().to_string();
        for d in ["tasks", "live", "links/by-id", "backups"] {
            fs::create_dir_all(at(d)).unwrap();
        }
        symlink("/dev/null", at("links/by-id/wwn-a")).unwrap();
        fs::write(at("disks.json"), r#"{"bays":{"by-path/pci-2":1,"by-path/pci-1":2},"spares":["by-id/wwn-gone","by-id/wwn-a"]}"#).unwrap();
        let (big, small) = ("4000000000000", "3000000000000");
        let disk = |size: &str, uuid: &str| {
            format!(
                r#"{{"blockdevices":[{{"name":"null","path":"/dev/null","type":"disk","size":{size},"uuid":{uuid}}}]}}"#
            )
        };
        let run = Fake::new(&[
            ("btrfs filesystem show", LOST),
            (
                "lsblk -J -b -d -o SIZE /dev/full",
                r#"{"blockdevices":[{"size":4000000000000}]}"#,
            ),
            ("lsblk -J -b -o", &disk(big, "null")),
            (
                "lsblk -J -d -o",
                r#"{"blockdevices":[{"model":"WD Red ","serial":"WX123456","type":"disk"}]}"#,
            ),
            ("lsblk -n -l -o", "disk\n"),
        ]);
        run.fail("systemd-run");
        let notices = notify::Store::new(at("notify"));
        let tasks = tasks::Store {
            dir: at("tasks"),
            live: at("live"),
        };
        let repair = Repair {
            ctx: Ctx {
                run: &run,
                paths: &p,
            },
            archives: &archives,
            notices: &notices,
            tasks: &tasks,
            settings: at("disks.json"),
            lock: at("lock/users.lock"),
            links: at("links"),
            backups: at("backups"),
        };
        let mark = at("work/broken-mirror");
        let passed = |minutes: u64| {
            let f = fs::File::options().write(true).open(&mark).unwrap();
            f.set_modified(SystemTime::now() - Duration::from_secs(60 * minutes))
                .unwrap();
            repair.run()
        };
        let tried = || !notices.list().unwrap().is_empty();

        repair.run().unwrap();
        passed(5).unwrap();
        assert!(!tried(), "too early");
        for (size, uuid, content) in [
            (small, "null", "disk\n"),
            (big, "null", "disk ext4\n"),
            (big, r#""abc""#, "disk\n"),
            (big, r#""aaaa""#, "disk\n"),
            (big, r#""cafe""#, "disk\n"),
        ] {
            fs::write(
                at("backups/abcdefghij.json"),
                r#"{"name":"USB","disk":"cafe"}"#,
            )
            .unwrap();
            run.say("lsblk -J -b -o", &disk(size, uuid));
            run.say("lsblk -n -l -o", content);
            passed(11).unwrap();
            assert!(
                !tried(),
                "a disk that does not fit was taken: {size} {uuid} {content}"
            );
        }
        run.say("lsblk -J -b -o", &disk(big, "null"));
        assert!(passed(11).is_err());
        let all = notices.list().unwrap();
        assert_eq!(
            (all[0].code.as_str(), all[0].level.as_str()),
            ("spare_failed", CRITICAL)
        );
        assert_eq!(
            (
                all[0].params["pool"].as_str(),
                all[0].params["disk"].as_str()
            ),
            ("mirror", "WD Red …3456")
        );
        // It is not tried for ever, and the rest of the settings is as it was.
        let left = r#"{"bays":{"by-path/pci-1":2,"by-path/pci-2":1},"spares":["by-id/wwn-gone"]}"#;
        assert_eq!(files::text(&repair.settings).unwrap(), left);
        let mode = fs::metadata(&repair.settings).unwrap().permissions().mode();
        assert_eq!(mode & 0o777, 0o644);
        assert!(!files::exists(&mark));
        let history = files::text(&at("tasks/tasks.json")).unwrap();
        assert!(
            history.contains(r#""kind":"pool_replace","object":"mirror""#)
                && history.contains(r#""state":"failed""#)
        );
    }

    #[test]
    fn names_of_disks() {
        let (_dir, p) = paths();
        let run = Fake::default();
        let (_a, archives) = archive::tests::paths();
        let notices = notify::Store::new("/nonexistent");
        let tasks = tasks::Store::default();
        let r = Repair {
            ctx: Ctx {
                run: &run,
                paths: &p,
            },
            archives: &archives,
            notices: &notices,
            tasks: &tasks,
            settings: String::new(),
            lock: String::new(),
            links: "/nonexistent".into(),
            backups: String::new(),
        };
        assert_eq!(r.device("/dev/sda").unwrap(), "/dev/sda");
        for bad in [
            "/dev/../etc",
            "/dev/",
            "by-id/../x",
            "by-id/..",
            "by-uuid/x",
            "sda",
            "by-id/gone",
        ] {
            assert!(r.device(bad).is_err(), "{bad}");
        }
        assert_eq!(r.title("/dev/sdq"), "sdq");
    }
}
