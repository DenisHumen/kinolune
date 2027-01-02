// SPDX-License-Identifier: MPL-2.0

//! Whether a disk is free to be erased.

use std::collections::HashMap;

use serde::Deserialize;

use super::Ctx;
use crate::{
    error::{Error, Result, said},
    files, json,
};

/// The label of a filesystem that holds backup copies (DIST-027).
const COPIES: &str = "kinolune-backup";

const MIN_SIZE: u64 = 1 << 30;

/// A whole free disk.
#[derive(Debug)]
pub struct Disk {
    pub path: String,
    pub size: u64,
    /// `alpha-admin` formatted it for backup copies.
    pub copies: bool,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Device {
    #[serde(rename = "type")]
    kind: String,
    size: u64,
    ro: bool,
    uuid: String,
    label: String,
    mountpoints: Vec<Option<String>>,
    children: Vec<Device>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Answer {
    blockdevices: Vec<Device>,
}

impl Device {
    /// It or anything on it is mounted or in use (an array or LVM shows as a
    /// child).
    fn busy(&self) -> bool {
        const USED: [&str; 6] = ["raid1", "raid5", "raid6", "raid10", "lvm", "crypt"];
        self.mountpoints.iter().flatten().any(|m| !m.is_empty())
            || self
                .children
                .iter()
                .any(|c| c.busy() || USED.contains(&c.kind.as_str()))
    }

    /// Why a filesystem on it may not go.
    fn taken<'a>(&self, uuids: &'a HashMap<String, String>) -> Option<&'a String> {
        let here = uuids.get(&self.uuid).filter(|_| !self.uuid.is_empty());
        here.or_else(|| self.children.iter().find_map(|c| c.taken(uuids)))
    }

    fn copies(&self) -> bool {
        self.label == COPIES || self.children.iter().any(Self::copies)
    }
}

/// Reads the disk at `path` and refuses one that is not a whole disk, is
/// read-only, mounted, in use or `taken` by a pool or a backup (the UUID of
/// its filesystem and why: the other disks of a btrfs pool show it unmounted).
pub fn check_disk(ctx: Ctx, path: &str, taken: &HashMap<String, String>) -> Result<Disk> {
    if !path.starts_with("/dev/") || path.contains("..") {
        return Err(Error::new(format!("{path:?} is not a device")));
    }
    let real = files::real(path).map_err(|e| Error::new(format!("{path}: {}", said(&e))))?;
    let out = ctx
        .run
        .run(
            "lsblk",
            &[
                "-J",
                "-b",
                "-o",
                "NAME,PATH,TYPE,SIZE,RO,UUID,LABEL,MOUNTPOINTS",
                &real,
            ],
        )
        .ok()
        .map_err(|e| e.after(format!("lsblk {real}")))?;
    let answer: Answer = json::parse(out.as_bytes()).unwrap_or_default();
    let [d] = answer.blockdevices.as_slice() else {
        return Err(Error::new(format!("lsblk {real}: unexpected answer")));
    };
    let why = if d.kind != "disk" {
        format!("is a {}, not a whole disk", d.kind)
    } else if d.ro {
        "is read-only".into()
    } else if d.busy() {
        "is in use (mounted or part of an array)".into()
    } else if let Some(why) = d.taken(taken) {
        why.clone()
    } else if d.size < MIN_SIZE {
        "is too small".into()
    } else {
        return Ok(Disk {
            path: real,
            size: d.size,
            copies: d.copies(),
        });
    };
    Err(Error::new(format!("{path} {why}")))
}

#[cfg(test)]
mod tests {
    use super::{super::tests::paths, *};
    use crate::run::tests::Fake;

    #[test]
    fn only_free_disks() {
        let (_dir, p) = paths();
        let taken = HashMap::from([("1a2b".to_string(), "belongs to a pool".to_string())]);
        let look = |dev: &str| {
            let run = Fake::new(&[("lsblk", &format!("{{\"blockdevices\":[{dev}]}}"))]);
            check_disk(
                Ctx {
                    run: &run,
                    paths: &p,
                },
                "/dev/null",
                &taken,
            )
        };
        let d = look(r#"{"name":"null","type":"disk","size":4000000000000,"ro":false,"uuid":null,"mountpoints":[null],"children":[{"type":"part","label":"kinolune-backup"}]}"#).unwrap();
        assert!(d.path == "/dev/null" && d.size == 4_000_000_000_000 && d.copies);
        for (dev, why) in [
            (
                r#"{"type":"part","size":4000000000000}"#,
                "/dev/null is a part, not a whole disk",
            ),
            (
                r#"{"type":"disk","size":4000000000000,"ro":true}"#,
                "read-only",
            ),
            (
                r#"{"type":"disk","size":4000000000000,"mountpoints":["/var"]}"#,
                "in use",
            ),
            (
                r#"{"type":"disk","size":4000000000000,"children":[{"type":"part","children":[{"type":"crypt"}]}]}"#,
                "in use",
            ),
            (
                r#"{"type":"disk","size":4000000000000,"children":[{"type":"part","uuid":"1a2b"}]}"#,
                "belongs to a pool",
            ),
            (r#"{"type":"disk","size":400}"#, "too small"),
            ("", "unexpected answer"),
        ] {
            let err = look(dev).unwrap_err().to_string();
            assert!(err.contains(why), "{err}");
        }
        let run = Fake::default();
        for path in ["null", "/dev/../etc/passwd"] {
            assert!(
                check_disk(
                    Ctx {
                        run: &run,
                        paths: &p
                    },
                    path,
                    &taken
                )
                .is_err()
            );
        }
        assert!(run.ran.borrow().is_empty());
    }
}
