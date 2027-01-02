// SPDX-License-Identifier: MPL-2.0

//! The notices of Kinolune OS (DIST-016): a disk of a pool failed, SMART
//! warns, a scrub found errors, a disk is filling up.
//!
//! They are one JSON file under a lock that the root programs and the admin
//! daemon (Go, `distro/admin/internal/notify`) share. The same problem (its
//! key) is one notice: it is counted and raised again, not repeated.

mod mail;
mod mime;
mod ntfy;
mod outside;
mod sources;
mod stops;
mod texts;
mod tls;

use std::{
    collections::BTreeMap,
    fs::{self, Permissions},
    os::unix::fs::PermissionsExt,
};

use serde::{Deserialize, Serialize};

use crate::{
    error::{Error, Result},
    files,
    json::{self, is_default},
    log,
    time::Time,
};

pub use outside::Sender;
pub use sources::{Event, from_mdadm, from_smartd, from_space, text};
pub use stops::Stops;

/// Where Kinolune OS keeps them.
pub const DIR: &str = "/var/lib/alpha/notify";

pub const INFO: &str = "info";
pub const WARNING: &str = "warning";
pub const CRITICAL: &str = "critical";

pub type Params = BTreeMap<String, String>;

/// One problem. The fields stand in the order of the file.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Notice {
    pub id: String,
    pub key: String,
    /// What happened; the pages and [`text`] word it.
    pub code: String,
    pub level: String,
    #[serde(skip_serializing_if = "is_default")]
    pub params: Params,
    pub first: Time,
    pub last: Time,
    pub count: i64,
    pub read: bool,
    /// When it was new or got worse; that is told outside (DIST-073).
    #[serde(skip_serializing_if = "is_default")]
    pub alarm: Time,
}

impl Notice {
    pub fn new(key: impl Into<String>, code: &str, level: &str, params: &[(&str, &str)]) -> Self {
        Self {
            key: key.into(),
            code: code.into(),
            level: level.into(),
            params: params
                .iter()
                .map(|(k, v)| ((*k).into(), (*v).into()))
                .collect(),
            ..Self::default()
        }
    }
}

/// The file of notices in a folder.
pub struct Store {
    dir: String,
    /// The oldest read ones go first.
    max: usize,
    now: Box<dyn Fn() -> Time>,
}

impl Store {
    pub fn new(dir: impl Into<String>) -> Self {
        Self {
            dir: dir.into(),
            max: 200,
            now: Box::new(Time::now),
        }
    }

    fn path(&self) -> String {
        format!("{}/notices.json", self.dir)
    }

    /// Changes the notices under an exclusive lock. What stays the same is not
    /// written.
    fn change<T>(&self, f: impl FnOnce(&mut Vec<Notice>) -> Result<T>) -> Result<T> {
        files::make_dir(&self.dir, 0o770)?;
        let lock = files::open_lock(&format!("{}/notices.lock", self.dir), 0o660, false)?;
        // Shared by root producers and the admin (group): whatever the umask.
        let _ = lock.set_permissions(Permissions::from_mode(0o660));
        lock.lock()?;
        let mut list = self.read()?.unwrap_or_default();
        let before = list.clone();
        let out = f(&mut list)?;
        // Each write starts kinolune-notify.path (BUG-876).
        if list != before {
            self.write(&list)?;
        }
        Ok(out)
    }

    fn write(&self, list: &[Notice]) -> Result<()> {
        let tmp = self.path() + ".tmp";
        files::write(&tmp, (json::pretty(&list)? + "\n").as_bytes(), 0o660)?;
        fs::set_permissions(&tmp, Permissions::from_mode(0o660))
            .map_err(|e| Error::io("chmod", &tmp, &e))?;
        files::rename(&tmp, &self.path())
    }

    fn read(&self) -> Result<Option<Vec<Notice>>> {
        let Some(data) = files::read(&self.path())? else {
            return Ok(None);
        };
        let list = json::parse(&data).ok();
        if list.is_none() {
            // A damaged file must not stop new notices: start over, keep it aside.
            let _ = fs::rename(self.path(), self.path() + ".bad");
        }
        Ok(list)
    }

    /// Records a notice. The same key raises the existing one again (unread,
    /// counted, the higher level kept).
    pub fn add(&self, mut n: Notice) -> Result<Notice> {
        if n.key.is_empty() || n.code.is_empty() {
            return Err(Error::new("notice needs a key and a code"));
        }
        if n.level.is_empty() {
            n.level = WARNING.into();
        }
        self.change(|list| {
            let now = (self.now)();
            if let Some(o) = list.iter_mut().find(|o| o.key == n.key) {
                let worse = rank(&n.level) > rank(&o.level);
                if o.read || worse {
                    o.alarm = now;
                }
                if worse {
                    o.level = n.level;
                }
                (o.code, o.params, o.last, o.read) = (n.code, n.params, now, false);
                o.count += 1;
                return Ok(o.clone());
            }
            n.id = files::hex(8)?;
            (n.first, n.last, n.alarm, n.count, n.read) = (now, now, now, 1, false);
            list.push(n.clone());
            while list.len() > self.max {
                let oldest = list.iter().position(|o| o.read).unwrap_or(0);
                list.remove(oldest);
            }
            Ok(n)
        })
    }

    /// Records a notice and says so in the log. kinolune-notify.path sees the
    /// file change and sends it out (DIST-073): whoever raises a notice may
    /// have no network, or no time to wait.
    pub fn raise(&self, n: Notice) -> Result<()> {
        let n = self.add(n)?;
        let (title, _) = text(&n, "en");
        log::info(
            "notice",
            &[
                ("code", n.code.into()),
                ("level", n.level.into()),
                ("key", n.key.into()),
                ("count", n.count.into()),
                ("title", title.into()),
            ],
        );
        Ok(())
    }

    /// Drops the notice with `key`: the problem is gone. Unknown keys are fine.
    pub fn resolve(&self, key: &str) -> Result<()> {
        self.change(|list| {
            list.retain(|o| o.key != key);
            Ok(())
        })
    }

    /// The notices, newest first.
    pub fn list(&self) -> Result<Vec<Notice>> {
        let mut list = self.read()?.unwrap_or_default();
        list.sort_by_key(|n| std::cmp::Reverse(n.last));
        Ok(list)
    }
}

fn rank(level: &str) -> u8 {
    match level {
        CRITICAL => 2,
        WARNING => 1,
        _ => 0,
    }
}

/// Language of the installation, for what goes out.
pub fn language() -> String {
    #[derive(Default, Deserialize)]
    #[serde(default)]
    struct Install {
        language: String,
    }
    let inst: Install = fs::read("/var/lib/alpha/install.json")
        .ok()
        .and_then(|data| json::parse(&data).ok())
        .unwrap_or_default();
    if inst.language.is_empty() {
        "en".into()
    } else {
        inst.language
    }
}

#[cfg(test)]
pub mod tests {
    use std::{cell::Cell, rc::Rc, time::Duration};

    use tempfile::TempDir;

    use super::*;

    /// A store in a folder of its own with a clock to turn.
    pub fn store() -> (TempDir, Store, Rc<Cell<Time>>) {
        let dir = tempfile::tempdir().unwrap();
        let clock = Rc::new(Cell::new(Time::unix(1000)));
        let c = Rc::clone(&clock);
        let store = Store {
            now: Box::new(move || c.get()),
            ..Store::new(dir.path().to_str().unwrap())
        };
        (dir, store, clock)
    }

    impl Store {
        /// As the page does; that one is Go.
        fn mark_read(&self) {
            self.change(|l| {
                l.iter_mut().for_each(|n| n.read = true);
                Ok(())
            })
            .unwrap();
        }
    }

    #[test]
    fn adds_counts_resolves() {
        let (_dir, s, clock) = store();
        let add = |code, level| s.add(Notice::new("raid:md127", code, level, &[])).unwrap();
        let a = add("raid_degraded", WARNING);
        assert_eq!((a.count, a.alarm), (1, clock.get()));
        s.mark_read();
        clock.set(clock.get() + Duration::from_secs(60));
        let b = add("raid_disk_failed", CRITICAL);
        assert_eq!((&b.id, b.count, b.read), (&a.id, 2, false));
        assert_eq!(
            (b.level.as_str(), b.code.as_str()),
            (CRITICAL, "raid_disk_failed")
        );
        assert_eq!((b.alarm, b.first), (clock.get(), a.first));
        // The same again: counted, not sent out again.
        clock.set(clock.get() + Duration::from_secs(60));
        let c = add("raid_disk_failed", WARNING);
        assert_eq!((c.alarm, c.last, c.count), (b.alarm, clock.get(), 3));
        let l = s.list().unwrap();
        assert_eq!((l.len(), l[0].level.as_str()), (1, CRITICAL));
        s.resolve("raid:md127").unwrap();
        assert!(s.list().unwrap().is_empty());
        assert!(s.add(Notice::new("", "x", "", &[])).is_err());
    }

    /// BUG-876: the checks resolve what is not there every few minutes. The
    /// file must stay as it is: a path unit starts a program at every write.
    #[test]
    fn resolve_writes_only_when_something_goes() {
        use std::os::unix::fs::MetadataExt;
        let (_dir, s, _) = store();
        s.add(Notice::new("raid:media", "raid_degraded", "", &[]))
            .unwrap();
        // Every write makes a new file, and this link keeps the old number busy.
        let kept = |name: &str| {
            let link = format!("{}/{name}", s.dir);
            fs::hard_link(s.path(), &link).unwrap();
            move || fs::metadata(link).unwrap().ino()
        };
        let file = || fs::metadata(s.path()).unwrap().ino();
        let before = kept("1");
        s.resolve("change:media").unwrap();
        assert_eq!(file(), before(), "written although nothing was resolved");
        s.resolve("raid:media").unwrap();
        assert!(s.list().unwrap().is_empty());
        let before = kept("2");
        s.resolve("raid:media").unwrap();
        assert_eq!(file(), before(), "an empty list is written again");
    }

    #[test]
    fn keeps_max() {
        let (_dir, mut s, _) = store();
        s.max = 3;
        for k in ["a", "b", "c", "d"] {
            s.add(Notice::new(k, "disk_smart", "", &[])).unwrap();
        }
        let keys: Vec<_> = s.list().unwrap().into_iter().map(|n| n.key).collect();
        assert_eq!(keys, ["b", "c", "d"]);
    }

    #[test]
    fn files_as_go_leaves_them() {
        let (dir, s, _) = store();
        // Nothing to resolve in no file: no file comes of it.
        s.resolve("x").unwrap();
        assert!(!files::exists(s.path()));
        s.add(Notice::new("x", "y", "", &[])).unwrap();
        s.resolve("x").unwrap();
        assert_eq!(files::text(&s.path()).unwrap(), "[]\n");
        for f in ["notices.json", "notices.lock"] {
            let mode = fs::metadata(dir.path().join(f))
                .unwrap()
                .permissions()
                .mode();
            assert_eq!(mode & 0o777, 0o660, "{f}");
        }
        fs::write(s.path(), "{broken").unwrap();
        s.add(Notice::new("x", "y", "", &[])).unwrap();
        assert_eq!(s.list().unwrap().len(), 1);
        assert_eq!(files::text(&(s.path() + ".bad")).unwrap(), "{broken");
    }

    /// What `alpha-admin` (Go) has written comes back byte for byte.
    #[test]
    fn same_bytes_as_go() {
        let go = r#"[
  {
    "id": "0011223344556677",
    "key": "space:/var",
    "code": "space_low",
    "level": "warning",
    "params": {
      "free": "1.5 TB",
      "message": "a \u003cb\u003e \u0026 «c» \u2028"
    },
    "first": "2027-01-01T10:00:00.123456789+02:00",
    "last": "2027-01-02T10:00:00Z",
    "count": 3,
    "read": true,
    "alarm": "2027-01-01T10:00:00.12+02:00"
  },
  {
    "id": "0011223344556678",
    "key": "stop:cut",
    "code": "stopped_hard",
    "level": "info",
    "first": "2027-01-01T10:00:00+02:00",
    "last": "2027-01-01T10:00:00+02:00",
    "count": 1,
    "read": false
  }
]"#;
        let l: Vec<Notice> = json::parse(go.as_bytes()).unwrap();
        assert_eq!(json::pretty(&l).unwrap(), go);
    }
}
