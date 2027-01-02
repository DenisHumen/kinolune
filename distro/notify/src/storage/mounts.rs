// SPDX-License-Identifier: MPL-2.0

//! Pools stay mounted when one of their disks dies, and nothing can be
//! written past a pool that is not mounted (BUG-398).

use std::{collections::HashMap, fs, thread, time::Duration};

use super::{
    Ctx, Paths, Pool,
    crypt::tidy_volumes,
    judge::{Problem, look},
    replace::pool_command,
    scripts,
};
use crate::{
    error::{Error, Errors, Result},
    files::{self, Temp},
    run::{Outside, Runner},
    sys,
};

/// A pool of several disks stays mounted when one of them goes (systemd would
/// stop the mount with the device its by-uuid link pointed to, DIST-017).
const NOT_BOUND: &str = "x-systemd.device-bound=false";

const SETTLE: Duration = Duration::from_millis(500);

/// systemd takes a mount down with its disk unless the option [`NOT_BOUND`]
/// says otherwise. The kernel does not know that option: libmount keeps it in
/// /run/mount/utab, under the name of the disk. btrfs shows a pool of several
/// disks under the name of one of them, and under another one once that disk is
/// lost or replaced. The option is not found then, and systemd ties the pool to
/// the new name. So the names in utab are kept right here, under the lock of
/// libmount; a remount does not do it.
///
/// It runs after every mount of a pool (kinolune-pool-mounts.service), when a
/// disk goes (90-kinolune-pools.rules), after a replacement, after a pool is
/// made and every five minutes, always in the mount namespace of the system.
/// That also repairs pools made earlier.
///
/// A pool that lacks one disk is mounted for reading only, and for writing
/// again when all its disks are there (BUG-421).
///
/// `up`: a pool that systemd could not mount is mounted here. Only after a
/// mount was tried, never by the timer: an administrator may have stopped the
/// pool on purpose, to check its disks.
pub fn keep_mounted(ctx: Ctx, up: bool) -> Result<()> {
    let p = ctx.paths;
    let mut errs = Errors::default();
    let mut targets = Vec::new();
    for pool in p.list() {
        tidy_volumes(ctx, &pool);
        if up {
            let (mounted, done) = bring_up(ctx, &pool);
            if mounted {
                mount_folders(ctx, &pool);
            }
            errs.add(done);
        }
        errs.add(reopen(ctx, &pool));
        for dir in [p.pool(&pool.name), p.media_of(&pool.name)] {
            let lock = [
                "--mount",
                "sh",
                "-c",
                scripts::LOCK,
                "kinolune-mounts",
                files::dir(&dir),
                files::base(&dir),
            ];
            let locked = ctx.run.run("unshare", &lock);
            errs.add(locked.or_said(format!("the folder under {dir} stays writable")));
            targets.push(dir);
        }
        targets.push(p.versions(&pool.name));
    }
    for pool in p.list().iter().filter(|x| !x.uuid.is_empty()) {
        errs.add(start_check(ctx, pool));
    }
    // A mount that comes while this runs starts no second run: systemd takes
    // the running one for it. So look again until nothing is new.
    for i in 0..20 {
        let changed = keep_option(p, &targets);
        let done = match &changed {
            Ok(changed) => !up || !changed && i > 0,
            Err(_) => true,
        };
        errs.add(changed);
        if done {
            break;
        }
        thread::sleep(SETTLE);
    }
    errs.done()
}

/// Mounts `dir` as its unit says, but from the disk `src` and without systemd,
/// which would wait for the disk that has the UUID of the pool. That name may
/// go to a disk that is being filled and not ready, or to one that was replaced
/// earlier and is still in the machine; btrfs refuses the latter ("File
/// exists").
fn mount_as(run: &dyn Runner, p: &Paths, dir: &str, src: &str, more: &str) -> Result<()> {
    let path = p.unit_path(dir);
    let unit = fs::read_to_string(&path).map_err(|e| Error::io("open", &path, &e))?;
    let value = |key: &str| {
        let mut all = unit.lines().rev().filter_map(|l| l.split_once('='));
        all.find(|(k, _)| *k == key).map_or("", |(_, v)| v)
    };
    let what = match value("What") {
        disk if disk.starts_with("/dev/disk/by-uuid/") => src,
        other => other,
    };
    let options = format!("{more}{}", value("Options"));
    run.run("mount", &["-o", &options, what, dir])
        .or_said(format!("mount {dir}"))?;
    Ok(())
}

/// Mounts the media folder of a mounted pool and its previous versions. Only
/// together with a pool that was not mounted: restoring a version takes the
/// folder down for a moment, and it must stay down then.
pub fn mount_folders(ctx: Ctx, pool: &Pool) {
    let (p, mnt) = (ctx.paths, ctx.paths.pool(&pool.name));
    let (src, more) = match mount_at(p, &mnt) {
        // Without "ro" btrfs opens the whole pool for writing.
        Some(m) if m.ro => (m.src, "ro,"),
        Some(m) => (m.src, ""),
        None => (format!("UUID={}", pool.uuid), ""),
    };
    for dir in [p.media_of(&pool.name), p.versions(&pool.name)] {
        if !sys::is_mount(dir.as_ref()) {
            let _ = mount_as(ctx.run, p, &dir, &src, more); // the pages tell
        }
    }
}

/// Mounts a pool of several disks that systemd could not, from a disk that is
/// up to date by its own records. What is not clear stays unmounted, and the
/// pages say why. Tells whether it is mounted now.
pub fn bring_up(ctx: Ctx, pool: &Pool) -> (bool, Result<()>) {
    let (p, mnt, uuid) = (ctx.paths, ctx.paths.pool(&pool.name), &pool.uuid);
    if sys::is_mount(mnt.as_ref()) || uuid.is_empty() || pool.profiles().is_none() {
        return (false, Ok(()));
    }
    let noted = |r: Result<()>| {
        r.map_err(|e| {
            e.after(format!(
                "pool {} is not mounted, its check cannot be noted",
                pool.name
            ))
        })
    };
    let v = look(ctx, uuid);
    let before = match v.problem {
        // The files are all there. Only for reading: what is written without
        // the disk lies in one copy, and the disk may come back with older data.
        Some(Problem::Missing) if v.one => match v.write {
            true => noted(p.mark_alone(uuid, v.generation)),
            false => Ok(()),
        },
        Some(_) => return (false, Ok(())),
        // Before the mount: from then on both disks look equally new.
        None if v.check => noted(p.mark(uuid, "wanted\n")),
        None => Ok(()),
    };
    let more = match v.problem {
        Some(_) => "degraded,ro,",
        None if v.cancel => "degraded,", // the only way btrfs mounts it without the new disk
        None => "",
    };
    let mounted = before.and_then(|()| mount_as(ctx.run, p, &mnt, &v.mount, more));
    if mounted.is_err() || v.problem.is_some() || !v.cancel {
        return (mounted.is_ok(), mounted);
    }
    let status = ctx.run.run("btrfs", &["replace", "status", "-1", &mnt]);
    if !status.out.contains("suspended on ") {
        return (true, Ok(()));
    }
    let cancel = ctx.run.run("btrfs", &["replace", "cancel", &mnt]);
    let canceled = cancel.or_said("the replacement that was cut off is not cancelled");
    (true, canceled.map(drop))
}

/// Mounts a pool that is open for reading only as it should be, when all its
/// disks are there: one that needed more time to start, or whose cable was
/// loose. It has to be taken down for that: btrfs would go on without the disk.
/// When somebody has a file open it stays as it is until the next run.
fn reopen(ctx: Ctx, pool: &Pool) -> Result<()> {
    let (p, mnt) = (ctx.paths, ctx.paths.pool(&pool.name));
    if pool.uuid.is_empty() || pool.profiles().is_none() {
        return Ok(());
    }
    // An administrator may have made a whole pool read-only: that one stays.
    let alone = mount_at(p, &mnt).is_some_and(|m| m.ro && m.degraded);
    if !alone || look(ctx, &pool.uuid).problem.is_some() {
        return Ok(());
    }
    for dir in [p.versions(&pool.name), p.media_of(&pool.name), mnt] {
        // systemd and this program may have mounted the same folder at the same
        // moment: it lies there twice then.
        for _ in 0..8 {
            if !sys::is_mount(dir.as_ref()) {
                break;
            }
            if ctx.run.run("umount", &[&dir]).err.is_some() {
                mount_folders(ctx, pool); // what was taken down already
                return Ok(());
            }
        }
    }
    let (_, done) = bring_up(ctx, pool);
    mount_folders(ctx, pool);
    done
}

/// Opens a pool that lacks a disk for writing, to put a new disk in its place.
/// From here on the missing one gets older, and this is noted first.
pub fn make_writable(ctx: Ctx, pool: &Pool) -> Result<()> {
    let p = ctx.paths;
    let v = look(ctx, &pool.uuid);
    if v.problem != Some(Problem::Missing) || !v.one {
        return Err(Error::new(format!(
            "pool {} cannot be opened for writing: its disks have changed",
            pool.name
        )));
    }
    p.mark_alone(&pool.uuid, v.generation)?;
    // The previous versions stay read-only.
    for dir in [p.pool(&pool.name), p.media_of(&pool.name)] {
        if sys::is_mount(dir.as_ref()) {
            Outside(ctx.run)
                .run("mount", &["-o", "remount,rw", &dir])
                .or_said(format!("mount -o remount,rw {dir}"))?;
        }
    }
    Ok(())
}

/// What is mounted at `dir` is open for reading only.
pub fn read_only(p: &Paths, dir: &str) -> bool {
    mount_at(p, dir).is_some_and(|m| m.ro)
}

impl Paths {
    /// The previous versions of the media folder of a pool.
    fn versions(&self, pool: &str) -> String {
        format!("{}/.snapshots", self.media_of(pool))
    }

    /// Notes that a disk with older data is in the pool. The check takes the
    /// mark away when both copies are the same ([`scripts::POOL`]).
    fn mark(&self, uuid: &str, text: &str) -> Result<()> {
        files::make_dir(&self.checks, 0o755)?;
        files::write(&self.check_mark(uuid), text.as_bytes(), 0o644)
    }

    /// Notes the generation from which on the pool is written without one of
    /// its disks. If that disk comes back, this explains why it is older, and
    /// the check makes both the same. The first note stays: the disk has not
    /// moved since.
    fn mark_alone(&self, uuid: &str, generation: u64) -> Result<()> {
        if self.alone(uuid) != 0 {
            return Ok(());
        }
        self.mark(uuid, &format!("alone {generation}\n"))
    }

    /// What [`Self::mark_alone`] noted, or 0.
    pub fn alone(&self, uuid: &str) -> u64 {
        let text = files::text(&self.check_mark(uuid)).unwrap_or_default();
        let generation = text.strip_prefix("alone ").unwrap_or(&text);
        generation.trim().parse().unwrap_or(0)
    }
}

/// Compares both copies of a marked pool in a unit of its own. A check that a
/// restart cut off begins again.
fn start_check(ctx: Ctx, pool: &Pool) -> Result<()> {
    let (p, name) = (ctx.paths, &pool.name);
    let mark = p.check_mark(&pool.uuid);
    if files::text(&mark).is_none_or(|text| text.starts_with("failed")) {
        return Ok(());
    }
    let mnt = p.pool(name);
    if !sys::is_mount(mnt.as_ref()) || read_only(p, &mnt) {
        return Ok(()); // for reading only there is one copy and nothing may be put right
    }
    if p.alone(&pool.uuid) != 0 && look(ctx, &pool.uuid).problem.is_some() {
        return Ok(()); // still without the disk: nothing to compare with
    }
    let unit = format!("kinolune-check-{name}.service");
    if ctx
        .run
        .run("systemctl", &["is-active", "--quiet", &unit])
        .err
        .is_none()
    {
        return Ok(());
    }
    ctx.run.run("systemctl", &["reset-failed", &unit]);
    let unit = format!("--unit={unit}");
    let about = format!("--description=Kinolune OS: both copies of the pool {name} are compared");
    let mut args = vec![
        &*unit,
        "--service-type=exec",
        "--expand-environment=no",
        &about,
    ];
    args.extend(pool_command(&pool.uuid, None, &mnt, &["", "", &mark]));
    ctx.run
        .run("systemd-run", &args)
        .or_said(format!("the check of pool {name} was not started"))?;
    Ok(())
}

/// Takes the mark of a pool away after a scrub without errors. Not the note
/// that it is without a disk: the scrub could not look at that one.
pub fn checked(p: &Paths, pool: &Pool) {
    if p.alone(&pool.uuid) == 0 {
        let _ = fs::remove_file(p.check_mark(&pool.uuid));
    }
}

#[derive(Debug, PartialEq)]
struct Mount {
    src: String,
    root: String,
    ro: bool,
    /// Mounted without one of its disks.
    degraded: bool,
}

/// What is mounted, by folder, from the text of mountinfo. The folders of the
/// pools have no letters that are escaped there.
fn mounts(info: &str) -> HashMap<&str, Mount> {
    // 30 1 0:40 / /var/srv/pools/media rw,noatime shared:1 - btrfs /dev/sdb rw
    let one = |l| {
        let (left, right) = str::split_once(l, " - ")?;
        let left: Vec<_> = left.split_whitespace().collect();
        let mut right = right.split_whitespace().skip(1);
        let [_, _, _, root, dir, options, ..] = left[..] else {
            return None;
        };
        let has = |options: &str, o| options.split(',').any(|x| x == o);
        let mount = Mount {
            src: right.next()?.into(),
            root: root.into(),
            ro: options.split(',').next() == Some("ro"),
            degraded: right.next().is_some_and(|o| has(o, "degraded")),
        };
        Some((dir, mount))
    };
    // Of several at one folder the last one lies on top.
    info.lines().filter_map(one).collect()
}

fn mount_at(p: &Paths, dir: &str) -> Option<Mount> {
    mounts(&files::text(&p.mountinfo)?).remove(dir)
}

/// Writes [`NOT_BOUND`] into utab for every target that is mounted, under the
/// disk the kernel names now. Tells whether something was new.
fn keep_option(p: &Paths, targets: &[String]) -> Result<bool> {
    let info = fs::read(&p.mountinfo).map_err(|e| Error::io("open", &p.mountinfo, &e))?;
    let info = String::from_utf8_lossy(&info);
    let mut mounted = mounts(&info);
    mounted.retain(|dir, _| targets.iter().any(|t| t == dir));
    if mounted.is_empty() {
        return Ok(false);
    }
    let _lock = files::lock(&format!("{}.lock", p.utab), 0o644, false)?;
    let old = files::read(&p.utab)?.unwrap_or_default();
    let old = String::from_utf8_lossy(&old);
    let mut new = String::new();
    for l in old.lines() {
        let target = l
            .split_whitespace()
            .rev()
            .find_map(|w| w.strip_prefix("TARGET="));
        let words: Vec<_> = match target.and_then(|t| mounted.remove(t)) {
            Some(m) => option_line(l, &m),
            None => l.split_whitespace().map(String::from).collect(),
        };
        new += &(words.join(" ") + "\n");
    }
    for t in targets {
        if let Some(m) = mounted.get(t.as_str()) {
            new += &format!(
                "SRC={} TARGET={t} ROOT={} OPTS={NOT_BOUND}\n",
                m.src, m.root
            );
        }
    }
    if new == old {
        return Ok(false);
    }
    // As libmount does: a new file in its place.
    Temp::new(files::dir(&p.utab), "utab.")?.put(&p.utab, new.as_bytes(), 0o644, false)?;
    // Closing this file is how libmount tells systemd to read the table anew.
    files::open_lock(&format!("{}.event", p.utab), 0o644, false)?;
    Ok(true)
}

/// A line of utab with the names and the option that it should have.
fn option_line(l: &str, m: &Mount) -> Vec<String> {
    let mut has_options = false;
    let mut words: Vec<_> = l
        .split_whitespace()
        .map(|w| match w.split_once('=') {
            Some(("SRC", _)) => format!("SRC={}", m.src),
            Some(("ROOT", _)) => format!("ROOT={}", m.root),
            Some(("OPTS", options)) => {
                has_options = true;
                match options {
                    "" => format!("OPTS={NOT_BOUND}"),
                    _ if options.split(',').any(|o| o == NOT_BOUND) => w.into(),
                    _ => format!("{w},{NOT_BOUND}"),
                }
            }
            _ => w.into(),
        })
        .collect();
    if !has_options {
        words.push(format!("OPTS={NOT_BOUND}"));
    }
    words
}

#[cfg(test)]
mod tests {
    use super::{super::tests::paths, *};
    use crate::run::tests::Fake;

    #[test]
    fn mountinfo() {
        let all = mounts(
            "30 1 0:40 / /p/a rw,noatime shared:1 - btrfs /dev/sdb rw,degraded,space_cache=v2
31 1 0:40 / /p/a ro,noatime - btrfs /dev/sdc ro
32 1 0:40 / /p/b ro - btrfs /dev/sdd ro,degraded
torn
",
        );
        assert_eq!(all.len(), 2);
        assert_eq!(
            (
                all["/p/a"].src.as_str(),
                all["/p/a"].ro,
                all["/p/a"].degraded
            ),
            ("/dev/sdc", true, false)
        );
        assert!(all["/p/b"].ro && all["/p/b"].degraded);
    }

    #[test]
    fn notes_of_a_pool() {
        let (_dir, p) = paths();
        assert_eq!(p.alone("1a2b"), 0);
        p.mark_alone("1a2b", 90).unwrap();
        p.mark_alone("1a2b", 95).unwrap();
        assert_eq!(files::text(&p.check_mark("1a2b")).unwrap(), "alone 90\n");
        let pool = Pool {
            uuid: "1a2b".into(),
            ..Pool::default()
        };
        checked(&p, &pool);
        assert_eq!(
            p.alone("1a2b"),
            90,
            "a scrub cannot look at a disk that is not there"
        );
        p.mark("1a2b", "wanted\n").unwrap();
        checked(&p, &pool);
        assert!(!files::exists(p.check_mark("1a2b")));
    }

    #[test]
    fn the_option_follows_the_name_of_the_disk() {
        let (_dir, p) = paths();
        p.add_pool("mirror", "1a2b", "btrfs raid1/raid1", "");
        let (pool, media) = (p.pool("mirror"), p.media_of("mirror"));
        // The kernel says sdg now; utab still has the lost sde, and nothing
        // about the versions.
        let info = format!(
            "30 1 0:40 / {pool} rw,noatime shared:1 - btrfs /dev/sdg rw
31 1 0:40 /media {media} rw,noatime shared:2 - btrfs /dev/sdg rw
32 31 0:40 /snapshots/media {media}/.snapshots ro,noatime shared:3 - btrfs /dev/sdg rw
33 1 0:50 / /mnt/usb rw - btrfs /dev/sdz rw
"
        );
        fs::write(&p.mountinfo, info).unwrap();
        let old = format!(
            "SRC=/dev/sde TARGET={pool} ROOT=/ OPTS={NOT_BOUND}
SRC=/dev/sdz TARGET=/mnt/usb ROOT=/ OPTS=uhelper=udisks2
SRC=/dev/sde TARGET={media} ROOT=/media OPTS=x-other
"
        );
        fs::write(&p.utab, old).unwrap();
        let want = format!(
            "SRC=/dev/sdg TARGET={pool} ROOT=/ OPTS={NOT_BOUND}
SRC=/dev/sdz TARGET=/mnt/usb ROOT=/ OPTS=uhelper=udisks2
SRC=/dev/sdg TARGET={media} ROOT=/media OPTS=x-other,{NOT_BOUND}
SRC=/dev/sdg TARGET={media}/.snapshots ROOT=/snapshots/media OPTS={NOT_BOUND}
"
        );
        let run = Fake::default();
        let ctx = Ctx {
            run: &run,
            paths: &p,
        };
        for _ in 0..2 {
            // The second time there is nothing to do.
            keep_mounted(ctx, true).unwrap();
            assert_eq!(files::text(&p.utab).unwrap(), want);
        }
        assert!(files::exists(format!("{}.event", p.utab)));
        for dir in [&p.pools, &p.media] {
            assert!(
                run.count(&format!("kinolune-mounts {dir} mirror")) > 0,
                "{dir} stays writable"
            );
        }
        // Not mounted: nothing to say about it, and no file is made.
        fs::write(
            &p.mountinfo,
            "33 1 0:50 / /mnt/usb rw - btrfs /dev/sdz rw\n",
        )
        .unwrap();
        fs::remove_file(&p.utab).unwrap();
        keep_mounted(ctx, true).unwrap();
        assert!(!files::exists(&p.utab));
        // One that is mounted while this runs is seen as well.
        let line = format!("30 1 0:40 / {pool} rw,noatime shared:1 - btrfs /dev/sdg rw\n");
        thread::scope(|s| {
            s.spawn(|| {
                thread::sleep(SETTLE / 2);
                fs::write(&p.mountinfo, line).unwrap();
            });
            let run = Fake::default();
            keep_mounted(
                Ctx {
                    run: &run,
                    paths: &p,
                },
                true,
            )
            .unwrap();
        });
        assert!(
            files::text(&p.utab)
                .unwrap()
                .contains(&format!("TARGET={pool} "))
        );
    }
}
