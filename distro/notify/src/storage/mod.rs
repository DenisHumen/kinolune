// SPDX-License-Identifier: MPL-2.0

//! The pools of the server as this program needs them: it looks how they are,
//! keeps them mounted and puts a waiting disk in the place of a dead one. What
//! a person does with a pool on the pages stays in `alpha-admin` (Go,
//! `distro/admin/internal/storage`); the files and units are the same.

mod change;
mod crypt;
mod disks;
mod health;
mod judge;
mod mounts;
mod replace;
mod scripts;

use std::time::Duration;

use crate::{
    error::Result,
    files,
    run::{Runner, line},
    sys,
};

pub use change::{Change, resume_change};
pub use crypt::physical;
pub use disks::{Disk, check_disk};
pub use health::{Health, Member, MemberState, State, status};
pub use mounts::{checked, keep_mounted, read_only};
pub use replace::{mirror, replace, reserve};

/// Where pools live; tests point them into a temporary folder.
pub struct Paths {
    /// systemd units of the mounts.
    pub units: String,
    /// Each pool's top level is mounted here.
    pub pools: String,
    /// A pool's `media` is mounted in the media folder.
    pub media: String,
    /// For locks and marks of this run of the system.
    pub work: String,
    /// Marks of pools whose copies have to be compared.
    checks: String,
    /// udev's links to filesystems.
    by_uuid: String,
    /// Names the encrypted disks of the pools (DIST-063).
    crypttab: String,
    /// Their keys.
    keys: String,
    /// The opened ones.
    mapper: String,
    /// What the kernel knows of disks.
    sys_block: String,
    mountinfo: String,
    /// Options of mounts that only libmount knows.
    utab: String,
    /// Whether a device is there.
    exists: fn(&Self, &str) -> bool,
    /// How long btrfs may take to begin a replacement.
    replace_wait: Duration,
}

impl Default for Paths {
    fn default() -> Self {
        Self {
            units: "/etc/systemd/system".into(),
            pools: "/var/srv/pools".into(),
            media: "/var/srv/media".into(),
            work: "/run/alpha-storage".into(),
            checks: "/var/lib/kinolune-pools".into(),
            by_uuid: "/dev/disk/by-uuid".into(),
            crypttab: "/etc/crypttab".into(),
            keys: "/etc/cryptsetup-keys.d".into(),
            mapper: "/dev/mapper".into(),
            sys_block: "/sys/block".into(),
            mountinfo: "/proc/self/mountinfo".into(),
            utab: "/run/mount/utab".into(),
            // An opened volume outlives its disk.
            exists: |p, dev| files::exists(dev) && p.backing(dev).is_some(),
            replace_wait: Duration::from_secs(20),
        }
    }
}

/// What one look at the system needs.
#[derive(Clone, Copy)]
pub struct Ctx<'a> {
    pub run: &'a dyn Runner,
    pub paths: &'a Paths,
}

impl Ctx<'_> {
    /// Runs a command and names it in the error.
    fn cmd(&self, name: &str, args: &[&str]) -> Result<String> {
        let ran = self.run.run(name, args).ok();
        ran.map_err(|e| e.after(line(name, args)))
    }
}

/// The name of a pool: it becomes a folder, a label and a unit without escaping.
pub fn valid_name(name: &str) -> bool {
    name.len() <= 16
        && name.starts_with(|c: char| c.is_ascii_lowercase())
        && name
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
}

/// How the files of a pool are protected, from the description of its mount.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Profiles<'a> {
    pub data: &'a str,
    pub meta: &'a str,
}

/// A pool, as its mount unit tells.
#[derive(Debug, Default, Clone)]
pub struct Pool {
    pub name: String,
    title: String,
    pub layout: String,
    pub uuid: String,
    /// The id of its key, "" when its disks are open.
    crypt: String,
    /// A part of the encrypted disk of the system (DIST-077).
    system_encrypted: bool,
    /// Its top level was mounted when the list was made.
    pub mounted: bool,
}

impl Pool {
    /// What people call it.
    pub fn label(&self) -> &str {
        if self.title.is_empty() {
            &self.name
        } else {
            &self.title
        }
    }

    /// `btrfs raid1/raid1c3`; `None` for a pool on an array of mdadm.
    fn profiles(&self) -> Option<Profiles<'_>> {
        let (data, meta) = self.layout.strip_prefix("btrfs ")?.split_once('/')?;
        let word =
            |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_');
        (word(data) && word(meta)).then_some(Profiles { data, meta })
    }
}

/// The systemd mount unit of a folder; names here need no escaping.
fn unit_name(dir: &str) -> String {
    dir.trim_matches('/').replace('/', "-") + ".mount"
}

impl Paths {
    pub fn pool(&self, name: &str) -> String {
        format!("{}/{name}", self.pools)
    }

    pub fn media_of(&self, name: &str) -> String {
        format!("{}/{name}", self.media)
    }

    fn unit_path(&self, dir: &str) -> String {
        format!("{}/{}", self.units, unit_name(dir))
    }

    /// The pools, from their mount units.
    pub fn list(&self) -> Vec<Pool> {
        let start = self.pools.trim_matches('/').replace('/', "-") + "-";
        files::names(&self.units)
            .iter()
            .filter(|n| n.starts_with(&start) && n.ends_with(".mount"))
            .filter_map(|n| files::text(&format!("{}/{n}", self.units)))
            .map(|unit| pool_of(&unit))
            .collect()
    }

    /// The mark of a pool that has to be checked. It lies on the disk of the
    /// system and outlives restarts.
    fn check_mark(&self, uuid: &str) -> String {
        format!("{}/{uuid}", self.checks)
    }

    #[cfg(test)]
    fn info(&self, name: &str) -> Pool {
        self.list().into_iter().find(|p| p.name == name).unwrap()
    }
}

fn pool_of(unit: &str) -> Pool {
    let value = |key: &str| {
        let found = unit
            .split('\n')
            .filter_map(|l| l.strip_prefix(key))
            .next_back();
        found.unwrap_or_default().to_string()
    };
    let id =
        |s: &String| s.len() == 12 && s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'));
    let place = value("Where=");
    let description = value("Description=");
    let layout = description.split_once('(').map_or("", |(_, l)| l);
    Pool {
        name: files::base(&place).into(),
        title: value("X-KinoluneTitle="),
        layout: layout.strip_suffix(')').unwrap_or(layout).into(),
        uuid: value("What=/dev/disk/by-uuid/"),
        crypt: Some(value("X-KinoluneCrypt="))
            .filter(id)
            .unwrap_or_default(),
        system_encrypted: value("X-KinoluneSystem=") == "encrypted",
        mounted: sys::is_mount(place.as_ref()),
    }
}

/// A counter btrfs prints. One too big for a number is still a count of errors,
/// never none.
pub fn count(s: &str) -> Option<u64> {
    let s = s.trim_start();
    let digits = &s[..s.find(|c: char| !c.is_ascii_digit()).unwrap_or(s.len())];
    (!digits.is_empty()).then(|| digits.parse().map_or(MOST, |n: u64| n.min(MOST)))
}

const MOST: u64 = i64::MAX as u64;

/// The numbers that stand right after some words in a text.
fn numbers_after<'a>(text: &'a str, words: &'a str) -> impl Iterator<Item = u64> + 'a {
    text.split(words).skip(1).filter_map(|rest| {
        let end = rest
            .find(|c: char| !c.is_ascii_digit())
            .unwrap_or(rest.len());
        rest[..end].parse().ok()
    })
}

#[cfg(test)]
pub mod tests {
    use std::fs;

    use tempfile::TempDir;

    use super::*;

    /// Paths in a folder of their own, without real disks.
    pub fn paths() -> (TempDir, Paths) {
        let dir = tempfile::tempdir().unwrap();
        let at = |name: &str| {
            let path = dir.path().join(name);
            fs::create_dir_all(&path).unwrap();
            path.to_str().unwrap().to_string()
        };
        let etc = at("etc");
        let paths = Paths {
            units: at("units"),
            pools: at("pools"),
            media: at("media"),
            work: at("work"),
            checks: at("checks"),
            by_uuid: at("by-uuid"),
            crypttab: format!("{etc}/crypttab"),
            keys: at("keys"),
            mapper: at("mapper"),
            sys_block: at("block"),
            mountinfo: format!("{etc}/mountinfo"),
            utab: format!("{etc}/utab"),
            exists: |_, _| true,
            replace_wait: Duration::from_millis(300),
        };
        (dir, paths)
    }

    impl Paths {
        pub fn with_exists(self, exists: fn(&Self, &str) -> bool) -> Self {
            Self { exists, ..self }
        }

        /// Writes the mount unit of a pool as `alpha-admin` does.
        pub fn add_pool(&self, name: &str, uuid: &str, layout: &str, more: &str) {
            let dir = self.pool(name);
            fs::create_dir_all(&dir).unwrap();
            fs::write(
                self.unit_path(&dir),
                format!("# Made by the Kinolune admin (DIST-015). Remove the pool there.\n[Unit]\n{more}Description=Kinolune pool {name} ({layout})\n\n[Mount]\nWhat=/dev/disk/by-uuid/{uuid}\nWhere={dir}\nType=btrfs\nOptions=subvolid=5,noatime\n"),
            )
            .unwrap();
        }
    }

    #[test]
    fn pools_from_units() {
        let (_dir, p) = paths();
        p.add_pool(
            "media",
            "1111-2222",
            "btrfs raid1/raid1c3",
            "X-KinoluneTitle=Фильмы\nX-KinoluneCrypt=0123456789ab\n",
        );
        p.add_pool(
            "tank",
            "3333",
            "mdadm raid5, btrfs single/dup",
            "X-KinoluneSystem=encrypted\nX-KinoluneCrypt=../x\n",
        );
        fs::write(format!("{}/other.mount", p.units), "Where=/x\n").unwrap();
        let l = p.list();
        assert_eq!(l.len(), 2);
        assert_eq!(
            (l[0].name.as_str(), l[0].label(), l[0].uuid.as_str()),
            ("media", "Фильмы", "1111-2222")
        );
        assert_eq!(
            l[0].profiles(),
            Some(Profiles {
                data: "raid1",
                meta: "raid1c3"
            })
        );
        assert_eq!((l[0].crypt.as_str(), l[0].mounted), ("0123456789ab", false));
        assert_eq!(
            (l[1].label(), l[1].layout.as_str()),
            ("tank", "mdadm raid5, btrfs single/dup")
        );
        assert!(l[1].profiles().is_none() && l[1].crypt.is_empty() && l[1].system_encrypted);
        assert!(valid_name("a1") && !valid_name("1a") && !valid_name("") && !valid_name("a-b"));
    }

    #[test]
    fn numbers() {
        let all: Vec<_> = numbers_after("devid 12 size devid x devid 3", "devid ").collect();
        assert_eq!(all, [12, 3]);
    }
}
