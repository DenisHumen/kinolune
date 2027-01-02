// SPDX-License-Identifier: MPL-2.0

//! Encrypted pools (DIST-063). Every disk of the pool is a LUKS2 volume, and
//! btrfs or mdadm lies on the opened volumes. One key opens all disks of a
//! pool; the system keeps it in a file on its own encrypted disk.
//!
//! A volume is called `kpool_<id>_<start of its LUKS UUID>`; the id is the
//! pool's for life. `/etc/crypttab` names the volumes.

use std::{
    collections::HashSet,
    fs,
    time::{Duration, SystemTime},
};

use super::{Change, Ctx, Health, Paths, Pool, State, health::of_disks};
use crate::{
    error::{Error, Result},
    files, sys,
};

/// A volume of an encrypted pool, as `/etc/crypttab` names it.
struct Volume {
    name: String,
    uuid: String,
}

/// A volume that its pool does not use.
#[derive(Debug, PartialEq)]
struct Stranger {
    name: String,
    open: bool,
}

impl Paths {
    fn key_file(&self, id: &str) -> String {
        format!("{}/kinolune-pool-{id}.key", self.keys)
    }

    fn volume(&self, name: &str) -> String {
        format!("{}/{name}", self.mapper)
    }

    fn volumes(&self, id: &str) -> Vec<Volume> {
        if id.is_empty() {
            return Vec::new();
        }
        let start = format!("kpool_{id}_");
        let text = files::text(&self.crypttab).unwrap_or_default();
        text.lines()
            .filter_map(|l| {
                let mut words = l.split_whitespace();
                let (name, uuid) = (words.next()?, words.next()?);
                name.starts_with(&start).then(|| Volume {
                    name: name.into(),
                    uuid: uuid.strip_prefix("UUID=").unwrap_or(uuid).into(),
                })
            })
            .collect()
    }

    /// Takes out the lines of the volumes `out` and adds another one. It is
    /// there after a power cut too: a pool whose crypttab forgets the newest
    /// disk starts without that disk.
    fn edit_crypttab(&self, out: &[&str], add: Option<&str>) -> Result<()> {
        let old = files::read(&self.crypttab)?.unwrap_or_default();
        let old = String::from_utf8_lossy(&old);
        let text: String = old
            .lines()
            .filter(|l| !l.is_empty())
            .filter(|l| {
                !l.split_whitespace()
                    .next()
                    .is_some_and(|w| out.contains(&w))
            })
            .chain(add)
            .map(|l| format!("{l}\n"))
            .collect();
        let new = format!("{}.new", self.crypttab);
        let _ = fs::remove_file(&new); // its mode may be another one
        files::write_synced(&new, text.as_bytes(), 0o600)?;
        files::rename_synced(&new, &self.crypttab)
    }

    /// The disk under an opened volume (`/dev/mapper/kpool_…`, `/dev/dm-3`),
    /// `None` when it was pulled out, and any other device itself.
    pub fn backing(&self, dev: &str) -> Option<String> {
        let mut name = files::base(dev).to_string();
        if !name.starts_with("dm-") {
            if files::base(files::dir(dev)) != "mapper" {
                return Some(dev.into());
            }
            name = files::base(&files::real(dev).ok()?).into();
        }
        let dir = format!("{}/{name}/slaves", self.sys_block);
        let disk = files::names(&dir)
            .into_iter()
            .find(|n| files::exists(format!("{dir}/{n}")))?;
        Some(format!("/dev/{disk}"))
    }
}

/// Names the disks, not the volumes on them: people know those.
pub fn physical(p: &Paths, mut h: Health) -> Health {
    for m in &mut h.members {
        m.device = p.backing(&m.device).unwrap_or_default();
    }
    h
}

fn cryptsetup(ctx: Ctx, args: &[&str]) -> Result<String> {
    let what = format!("cryptsetup {}", args[0]);
    ctx.run.run("cryptsetup", args).or_said(what)
}

/// Opens the disk `dev` and sees to it that every start does. Returns the name
/// of the volume.
fn open_volume(ctx: Ctx, id: &str, dev: &str) -> Result<String> {
    let out = cryptsetup(ctx, &["luksUUID", dev])?;
    let uuid = out.trim();
    if !is_uuid(uuid) {
        return Err(Error::new(format!("{dev} has no LUKS UUID")));
    }
    let name = format!("kpool_{id}_{}", &uuid[..8]);
    let key = ctx.paths.key_file(id);
    // An SSD must learn which blocks are free, or it gets slow.
    let open = [
        "open",
        "--type",
        "luks2",
        "--allow-discards",
        "--persistent",
        "--key-file",
        &key,
        dev,
        &name,
    ];
    cryptsetup(ctx, &open)?;
    let line = format!("{name} UUID={uuid} {key} luks,nofail,discard");
    if let Err(e) = ctx.paths.edit_crypttab(&[&name], Some(&line)) {
        let _ = cryptsetup(ctx, &["close", &name]);
        return Err(e);
    }
    Ok(name)
}

fn is_uuid(s: &str) -> bool {
    let parts: Vec<_> = s.split('-').map(str::len).collect();
    parts == [8, 4, 4, 4, 12]
        && s.bytes()
            .all(|b| matches!(b, b'-' | b'0'..=b'9' | b'a'..=b'f'))
}

/// Makes a volume of a disk for the pool and opens it. Its path stands in for
/// the disk from here on.
fn encrypt(ctx: Ctx, pool: &Pool, dev: &str) -> Result<String> {
    let id = &pool.crypt;
    ctx.run
        .run("wipefs", &["-a", dev])
        .or_said(format!("wipefs {dev}"))?;
    let label = format!("kinolune:{}:{id}", pool.name);
    // The key is random, a slow hash would protect nothing.
    let hash = ["--pbkdf", "pbkdf2", "--pbkdf-force-iterations", "1000"];
    let format = [
        "luksFormat",
        "--batch-mode",
        "--type",
        "luks2",
        "--label",
        &label,
    ];
    let key = ["--key-file", &ctx.paths.key_file(id), dev];
    cryptsetup(ctx, &[&format[..], &hash, &key].concat())?;
    let name = open_volume(ctx, id, dev)?;
    let known = ctx.run.run("systemctl", &["daemon-reload"]);
    if let Err(e) = known.or_said("systemctl daemon-reload") {
        forget_volumes(ctx, &[&name]);
        return Err(e);
    }
    Ok(ctx.paths.volume(&name))
}

/// Closes volumes; nothing opens them any more.
pub fn forget_volumes(ctx: Ctx, names: &[&str]) {
    for name in names {
        let _ = cryptsetup(ctx, &["close", "--deferred", name]);
    }
    let _ = ctx.paths.edit_crypttab(names, None);
    ctx.run.run("systemctl", &["daemon-reload"]);
}

/// Makes a disk ready to join the pool: empty, or a volume of it. Returns the
/// device that joins.
pub fn new_disk(ctx: Ctx, pool: &Pool, dev: &str) -> Result<String> {
    if pool.system_encrypted {
        return Err(Error::new("the pool cannot be changed: system_encrypted"));
    }
    if pool.crypt.is_empty() {
        ctx.run
            .run("wipefs", &["-a", dev])
            .or_said(format!("wipefs -a {dev}"))?;
        return Ok(dev.into());
    }
    encrypt(ctx, pool, dev)
}

/// The volumes that are not among the `used` devices of their pool. While a
/// disk may be joining, only the ones with something on them (`full`) count.
fn strangers(
    p: &Paths,
    all: &[Volume],
    used: &[String],
    full: Option<&HashSet<String>>,
) -> Vec<Stranger> {
    all.iter()
        .filter_map(|v| {
            let real = files::real(&p.volume(&v.name)).ok();
            let ours = real.as_ref().is_some_and(|r| used.contains(r));
            if ours || full.is_some_and(|f| !f.contains(&v.name)) {
                return None;
            }
            Some(Stranger {
                name: v.name.clone(),
                open: real.is_some(),
            })
        })
        .collect()
}

/// Opens a disk that came too late for the start, and closes one that was
/// replaced or taken out of its pool.
pub fn tidy_volumes(ctx: Ctx, pool: &Pool) {
    let p = ctx.paths;
    let all = p.volumes(&pool.crypt);
    for v in &all {
        if !files::exists(p.volume(&v.name)) && files::exists(format!("{}/{}", p.by_uuid, v.uuid)) {
            let unit = format!("systemd-cryptsetup@{}.service", v.name);
            ctx.run.run("systemctl", &["start", &unit]);
        }
    }
    let Ok(changed) = fs::metadata(&p.crypttab).and_then(|m| m.modified()) else {
        return;
    };
    if all.is_empty() {
        return;
    }
    // A disk that is joining at this moment does not belong to the pool yet,
    // and it has just been written into crypttab. The helper has six minutes
    // for it. It is empty until the pool takes it; one that had something on it
    // before the look at the pool and is not in it is a replaced one that came
    // back. That one is let go at once: somebody wants to use it.
    let joining = match SystemTime::now().duration_since(changed) {
        Ok(age) => age < Duration::from_secs(15 * 60),
        Err(_) => true,
    };
    let is_empty = |name: &str| {
        let args = ["-p", "-s", "TYPE", "-o", "value", &p.volume(name)];
        ctx.run.run("blkid", &args).out.trim().is_empty()
    };
    let full: Option<HashSet<_>> = joining.then(|| {
        let names = all.iter().map(|v| v.name.clone());
        names.filter(|n| !is_empty(n)).collect()
    });
    if full.as_ref().is_some_and(HashSet::is_empty) {
        return;
    }
    let h = of_disks(ctx, pool);
    if !sys::is_mount(p.pool(&pool.name).as_ref())
        || h.state != State::Ok
        || Change::load(p, pool).is_some()
    {
        return;
    }
    let used: std::io::Result<Vec<_>> = h.members.iter().map(|m| files::real(&m.device)).collect();
    let Ok(used) = used else {
        return;
    };
    let gone = strangers(p, &all, &used, full.as_ref());
    if gone.is_empty() || gone.len() == all.len() {
        return;
    }
    let empty: Vec<_> = gone
        .iter()
        .filter(|s| s.open)
        .filter_map(|s| p.backing(&p.volume(&s.name)).filter(|_| is_empty(&s.name)))
        .collect();
    let names: Vec<_> = gone.iter().map(|s| s.name.as_str()).collect();
    forget_volumes(ctx, &names);
    // Nothing of the pool is left on them. With its header such a disk would
    // still pass for one of the pool, and with a key that is no longer good.
    for dev in &empty {
        if cryptsetup(ctx, &["luksErase", "--batch-mode", dev]).is_ok() {
            ctx.run.run("wipefs", &["-a", dev]);
        }
    }
}

#[cfg(test)]
mod tests {
    use std::os::unix::fs::{PermissionsExt, symlink};

    use super::{super::tests::paths, *};
    use crate::run::tests::Fake;

    #[test]
    fn disk_under_a_volume() {
        let (_dir, p) = paths();
        let (slaves, disk) = (
            format!("{}/dm-3/slaves", p.sys_block),
            format!("{}/sdb", p.sys_block),
        );
        fs::create_dir_all(&slaves).unwrap();
        fs::create_dir(&disk).unwrap();
        symlink(&disk, format!("{slaves}/sdb")).unwrap();
        assert_eq!(p.backing("/dev/dm-3").as_deref(), Some("/dev/sdb"));
        assert_eq!(p.backing("/dev/sdc").as_deref(), Some("/dev/sdc"));
        fs::remove_dir(&disk).unwrap(); // pulled out
        assert_eq!(p.backing("/dev/dm-3"), None);
        assert_eq!(p.backing("/dev/mapper/nothing"), None);
    }

    /// A replaced disk that is plugged in again is let go at once; one that is
    /// just joining, and is not in the pool yet, never.
    #[test]
    fn strange_volumes() {
        let (dir, p) = paths();
        let (mut all, mut used) = (Vec::new(), Vec::new());
        for (i, name) in ["1", "2", "old", "new", "lost"].iter().enumerate() {
            let name = format!("kpool_a_{name}");
            if i < 4 {
                let at = dir.path().join(format!("dm-{i}"));
                fs::write(&at, "").unwrap();
                symlink(&at, p.volume(&name)).unwrap();
                if i < 2 {
                    used.push(files::real(at.to_str().unwrap()).unwrap());
                }
            }
            all.push(Volume {
                name,
                uuid: String::new(),
            });
        }
        let names = |full: Option<&HashSet<String>>| {
            let found = strangers(&p, &all, &used, full);
            let all: Vec<_> = found
                .iter()
                .map(|s| (s.name.replace("kpool_a_", ""), s.open))
                .collect();
            all
        };
        let s = |name: &str, open| (name.to_string(), open);
        let full = ["1", "2", "old"].map(|n| format!("kpool_a_{n}")).into();
        assert_eq!(
            names(Some(&full)),
            [s("old", true)],
            "while a disk may be joining"
        );
        assert_eq!(
            names(None),
            [s("old", true), s("new", true), s("lost", false)],
            "later"
        );
    }

    #[test]
    fn a_disk_joins_an_encrypted_pool() {
        let (_dir, p) = paths();
        fs::write(
            &p.crypttab,
            "# ours\n\nluks-root UUID=1 none\nkpool_0123456789ab_11111111 UUID=x key luks\n",
        )
        .unwrap();
        p.add_pool(
            "media",
            "1a2b",
            "btrfs raid1/raid1",
            "X-KinoluneCrypt=0123456789ab\n",
        );
        let pool = p.info("media");
        let run = Fake::new(&[(
            "cryptsetup luksUUID",
            "883e6f37-21af-4df5-bb95-a2816216a869\n",
        )]);
        let ctx = Ctx {
            run: &run,
            paths: &p,
        };
        let at = new_disk(ctx, &pool, "/dev/sdx").unwrap();
        assert_eq!(at, p.volume("kpool_0123456789ab_883e6f37"));
        let key = p.key_file("0123456789ab");
        assert_eq!(
            *run.ran.borrow(),
            [
                "wipefs -a /dev/sdx".to_string(),
                format!(
                    "cryptsetup luksFormat --batch-mode --type luks2 --label kinolune:media:0123456789ab --pbkdf pbkdf2 --pbkdf-force-iterations 1000 --key-file {key} /dev/sdx"
                ),
                "cryptsetup luksUUID /dev/sdx".into(),
                format!(
                    "cryptsetup open --type luks2 --allow-discards --persistent --key-file {key} /dev/sdx kpool_0123456789ab_883e6f37"
                ),
                "systemctl daemon-reload".into(),
            ]
        );
        let rest = "# ours\nluks-root UUID=1 none\nkpool_0123456789ab_11111111 UUID=x key luks\n";
        let line = format!(
            "kpool_0123456789ab_883e6f37 UUID=883e6f37-21af-4df5-bb95-a2816216a869 {key} luks,nofail,discard\n"
        );
        assert_eq!(files::text(&p.crypttab).unwrap(), format!("{rest}{line}"));
        assert_eq!(
            fs::metadata(&p.crypttab).unwrap().permissions().mode() & 0o777,
            0o600
        );
        assert_eq!(p.volumes("0123456789ab").len(), 2);
        // It did not join after all.
        forget_volumes(ctx, &[files::base(&at)]);
        assert_eq!(files::text(&p.crypttab).unwrap(), rest);

        run.fail("systemctl daemon-reload");
        assert!(new_disk(ctx, &pool, "/dev/sdx").is_err());
        assert_eq!(files::text(&p.crypttab).unwrap(), rest);
        run.say("cryptsetup luksUUID", "no\n");
        assert!(
            new_disk(ctx, &pool, "/dev/sdx")
                .unwrap_err()
                .to_string()
                .contains("no LUKS UUID")
        );
    }
}
