// SPDX-License-Identifier: MPL-2.0

//! A new disk in the place of a dead one, and the room and the second copies
//! that a mirror needs for it.

use std::{thread, time::Instant};

use super::{
    Ctx, MemberState, Pool, Profiles, State, change,
    crypt::{forget_volumes, new_disk},
    health::{is_replacing, status},
    mounts::{make_writable, mount_folders},
    scripts,
};
use crate::{
    error::{Error, Kind, Result},
    files,
    run::{Outside, kernel_name},
    sys,
};

/// [`scripts::POOL`] for a pool: with a devid in `more` it replaces that disk
/// first. Then everything that is not stored as the layout says is brought into
/// it; what is right already is left alone ("soft"). Without --force btrfs
/// refuses to touch the copies of its own system area.
pub fn pool_command<'a>(
    uuid: &'a str,
    layout: Option<Profiles<'a>>,
    mnt: &'a str,
    more: &[&'a str],
) -> Vec<&'a str> {
    let p = layout.unwrap_or(Profiles { data: "", meta: "" });
    let script = ["sh", "-c", scripts::POOL, "kinolune-pool"];
    [&script[..], &[mnt, uuid, p.data, p.meta], more].concat()
}

/// Puts the new disk `dev` in place of the failed or missing one of the pool:
/// `mdadm --add` after removing what failed, or `btrfs replace` of the missing
/// device. The rebuild runs on in the background.
pub fn replace(ctx: Ctx, pool: &Pool, dev: &str) -> Result<()> {
    let md = format!("/dev/md/{}", pool.name);
    if kernel_name(&md).is_empty() {
        return replace_in_btrfs(ctx, pool, dev);
    }
    joining(ctx, pool, dev, |disk| {
        // Members that failed or vanished leave the array first; none is fine.
        ctx.run.run("mdadm", &[&md, "--remove", "failed"]);
        ctx.run.run("mdadm", &[&md, "--remove", "detached"]);
        ctx.cmd("mdadm", &[&md, "--add", disk])?;
        Ok(())
    })
}

/// Makes the disk ready and gives it to `f`. When that fails a volume on it is
/// closed: the disk is free again for the next try.
fn joining(ctx: Ctx, pool: &Pool, dev: &str, f: impl FnOnce(&str) -> Result<()>) -> Result<()> {
    let disk = new_disk(ctx, pool, dev)?;
    let done = f(&disk);
    if done.is_err() && disk != dev {
        forget_volumes(ctx, &[files::base(&disk)]);
    }
    done
}

fn replace_in_btrfs(ctx: Ctx, pool: &Pool, dev: &str) -> Result<()> {
    let (name, mnt) = (&pool.name, ctx.paths.pool(&pool.name));
    let mut h = status(ctx, pool);
    let was_mounted = sys::is_mount(mnt.as_ref());
    if h.change.is_some() && was_mounted {
        // The dead disk comes first; the timer goes on with the change afterwards.
        stop_change(ctx, pool);
    }
    if !was_mounted && h.state == State::Degraded {
        // Lost a disk before this boot: btrfs mounts it only degraded, and
        // only a mounted filesystem tells which devid is missing (BUG-358).
        if pool.uuid.is_empty() {
            return Err(Error::new("the pool's filesystem is unknown"));
        }
        // The name with the UUID may be that of a disk replaced earlier.
        let there = h.members.iter().find(|m| !m.device.is_empty());
        let src = there.map_or(format!("UUID={}", pool.uuid), |m| m.device.clone());
        // By systemd, not here: the helper of the admin has mounts of its own,
        // and what it mounts itself nobody else sees, not the unit that
        // replaces either. systemd must not take it down again because a disk
        // of it is missing.
        ctx.cmd(
            "systemd-run",
            &[
                "--wait",
                "--collect",
                "--quiet",
                &format!("--description=Kinolune OS: mount the pool {name}"),
                "mount",
                "-o",
                "degraded,subvolid=5,compress=zstd:1,noatime,x-systemd.device-bound=no",
                &src,
                &mnt,
            ],
        )?;
        h = status(ctx, pool);
    }
    let outside = Outside(ctx.run);
    let outside = Ctx {
        run: &outside,
        ..ctx
    };
    if h.state == State::Rebuilding {
        if was_mounted {
            // Also one that btrfs took up again when the pool was mounted.
            return Err(Error::new("a disk of this pool is being replaced already"));
        }
        // A restart had cut a replacement off, and btrfs goes on with it.
        mount_folders(outside, pool);
        return Ok(());
    }
    let broken = h
        .members
        .iter()
        .find(|m| m.state != MemberState::Ok && m.devid > 0);
    let Some(devid) = broken.map(|m| m.devid) else {
        return Err(Error::new(
            "no failed or missing disk to replace in this pool",
        ));
    };
    if h.read_only {
        make_writable(ctx, pool)?;
    }
    let done = joining(ctx, pool, dev, |disk| {
        // A check of both copies stands in the way; its mark stays, it begins
        // again.
        ctx.run.run(
            "systemctl",
            &["stop", &format!("kinolune-check-{name}.service")],
        );
        // The folders of the pool, if they went down with it. When one does
        // not come back the replacement goes on, and the pages say so.
        mount_folders(outside, pool);
        // They may have come under the name of another disk than the pool has
        // (BUG-398).
        outside
            .run
            .run("/usr/libexec/alpha/alpha-notify", &["mounts"]);
        start_replace(ctx, pool, devid, disk, &mnt)
    });
    if done.is_err() && h.read_only {
        // The pool goes back to what it was. With a file open for writing it
        // stays so.
        outside.run.run("mount", &["-o", "remount,ro", &mnt]);
    }
    done
}

/// Ends the job of a change; the note stays.
fn stop_change(ctx: Ctx, pool: &Pool) {
    let (mnt, unit) = (ctx.paths.pool(&pool.name), change::unit(&pool.name));
    // The kernel ends its work at the next step and only then does the job end.
    ctx.run
        .run("systemctl", &["kill", "--kill-whom=main", &unit]);
    ctx.run.run("btrfs", &["balance", "cancel", &mnt]);
    ctx.run.run("btrfs", &["device", "remove", "cancel", &mnt]);
    ctx.run.run("systemctl", &["stop", &unit]);
}

/// Runs `btrfs replace` as a unit of its own and returns when it has begun. Not
/// as a child: the kernel copies in the name of the process that asked, and
/// drops the replacement when that process is killed (BUG-396).
///
/// Then the same unit mirrors what was written while the disk was missing:
/// btrfs keeps it in one copy, on the old disk, also after the replacement.
/// Were that disk to die next, the pool would be lost (BUG-396).
fn start_replace(ctx: Ctx, pool: &Pool, devid: u64, disk: &str, mnt: &str) -> Result<()> {
    let status = || ctx.run.run("btrfs", &["replace", "status", "-1", mnt]).out;
    let before = status();
    let unit = format!("kinolune-replace-{}.service", pool.name);
    // Left over from a replacement that failed; systemd-run refuses its name.
    ctx.run.run("systemctl", &["reset-failed", &unit]);
    let (unit_arg, devid) = (format!("--unit={unit}"), devid.to_string());
    let about = format!(
        "--description=Kinolune OS: a new disk for the pool {}",
        pool.name
    );
    let note = ctx.paths.check_mark(&pool.uuid);
    let mut args = vec![
        &*unit_arg,
        "--service-type=exec",
        "--expand-environment=no",
        &about,
    ];
    let more = [&*devid, disk, "", &note];
    args.extend(pool_command(&pool.uuid, pool.profiles(), mnt, &more));
    ctx.run
        .run("systemd-run", &args)
        .or_said("the replacement was not started")?;
    let wait = ctx.paths.replace_wait;
    let end = Instant::now() + wait;
    loop {
        let now = status();
        let new = now != before;
        if is_replacing(&now) || new && now.contains("finished on ") {
            return Ok(());
        }
        // While the unit runs, a replacement that btrfs ended is asked for again.
        let show = ["show", "--property=ActiveState,ExecMainStatus", &unit];
        let unit_says = ctx.run.run("systemctl", &show).out;
        if unit_says.contains("ActiveState=failed") {
            return Err(Error::new(if unit_says.contains("ExecMainStatus=28\n") {
                // The pool is as it was, its files can be read (BUG-420).
                "btrfs has too little free space in the pool to replace the disk".into()
            } else if new && (now.contains("canceled on ") || now.contains("suspended on ")) {
                format!("the replacement was cut off: {}", now.trim())
            } else {
                format!("btrfs did not start the replacement, see `journalctl -u {unit}`")
            }));
        }
        if Instant::now() > end {
            return Err(Error::new("btrfs does not say that the replacement began"));
        }
        thread::sleep(wait / 100);
    }
}

/// Keeps room for a replacement in a healthy btrfs mirror (BUG-420). It does
/// nothing when the room is there; pools of earlier versions get it, too. An
/// error of the kind [`Kind::NoReserve`]: a disk of this pool could not be
/// replaced if it died now.
pub fn reserve(ctx: Ctx, pool: &Pool) -> Result<()> {
    let Some(layout) = pool.profiles().filter(|l| l.data.starts_with("raid1")) else {
        return Ok(());
    };
    let mnt = ctx.paths.pool(&pool.name);
    let args = [
        "-c",
        scripts::RESERVE,
        "kinolune-pool",
        &mnt,
        &pool.uuid,
        layout.data,
    ];
    let ran = ctx.run.run("sh", &args);
    if ran.err.is_some() && ran.out.trim().ends_with("no room") {
        let text = "the pool is too full to keep room for replacing a disk";
        return Err(Error::of(Kind::NoReserve, text));
    }
    ran.or_said("room for a replacement")?;
    Ok(())
}

/// Finishes what a replacement leaves when it is cut off, and heals pools
/// repaired before BUG-396 was fixed. In a unit of its own, like the
/// replacement. A second one while the first runs is refused by systemd.
pub fn mirror(ctx: Ctx, pool: &Pool) -> Result<()> {
    let Some(layout) = pool.profiles() else {
        return Ok(());
    };
    let (name, mnt) = (&pool.name, ctx.paths.pool(&pool.name));
    let unit = format!("kinolune-mirror-{name}.service");
    ctx.run.run("systemctl", &["reset-failed", &unit]);
    let unit = format!("--unit={unit}");
    let about = format!("--description=Kinolune OS: a second copy in the pool {name}");
    let mut args = vec![
        &*unit,
        "--service-type=exec",
        "--expand-environment=no",
        &about,
    ];
    args.extend(pool_command(&pool.uuid, Some(layout), &mnt, &[]));
    ctx.run
        .run("systemd-run", &args)
        .or_said("the second copy was not started")?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::{cell::RefCell, fs};

    use super::{
        super::{
            Paths,
            health::tests::{SHOW_TWO, lost_disk},
            tests::paths,
        },
        *,
    };
    use crate::run::{Ran, Runner, tests::Fake};

    const GOES_ON: &str = "0.1% done, 0 write errs, 0 uncorr. read errs";

    fn mirror_pool(p: &Paths) -> Pool {
        p.add_pool("mirror", "1a2b", "btrfs raid1/raid1", "");
        p.info("mirror")
    }

    /// Fails at once where the real one would wait for what never comes.
    fn answer(out: impl Into<String>) -> Ran {
        Ran {
            out: out.into(),
            err: None,
        }
    }

    #[test]
    fn second_copy_in_its_own_unit() {
        let (_dir, p) = paths();
        let (pool, run) = (mirror_pool(&p), Fake::default());
        mirror(
            Ctx {
                run: &run,
                paths: &p,
            },
            &pool,
        )
        .unwrap();
        let end = format!(
            "{} kinolune-pool {} 1a2b raid1 raid1",
            scripts::POOL,
            p.pool("mirror")
        );
        assert!(run.ran.borrow().last().unwrap().ends_with(&end));
        assert_eq!(
            run.count("systemd-run --unit=kinolune-mirror-mirror.service"),
            1
        );
        assert_eq!(run.count("--expand-environment=no"), 1);
    }

    /// A pool in which btrfs finds no room.
    struct Full(RefCell<Vec<String>>);

    impl Runner for Full {
        fn run(&self, name: &str, args: &[&str]) -> Ran {
            self.0.borrow_mut().push(crate::run::line(name, args));
            Ran {
                out: "ERROR: unable to resize\nno room\n".into(),
                err: Some(Error::new("exit status 28")),
            }
        }
    }

    #[test]
    fn room_for_a_replacement() {
        let (_dir, p) = paths();
        let (pool, run) = (mirror_pool(&p), Full(RefCell::default()));
        let ctx = Ctx {
            run: &run,
            paths: &p,
        };
        assert_eq!(reserve(ctx, &pool).unwrap_err().kind, Kind::NoReserve);
        let ran = run.0.take();
        assert!(ran.len() == 1 && ran[0].ends_with(&format!(" {} 1a2b raid1", p.pool("mirror"))));
        // Not a mirror.
        p.add_pool("other", "3c4d", "btrfs single/dup", "");
        reserve(ctx, &p.info("other")).unwrap();
        assert!(run.0.borrow().is_empty());
    }

    /// Plays btrfs and systemd: status answers from a list, the last one
    /// repeats.
    struct Play {
        fake: Fake,
        status: RefCell<Vec<&'static str>>,
        unit: &'static str,
        no_unit: bool,
    }

    impl Runner for Play {
        fn run(&self, name: &str, args: &[&str]) -> Ran {
            let ran = self.fake.run(name, args);
            match (name, args) {
                ("btrfs", ["replace", "status", ..]) => {
                    let mut all = self.status.borrow_mut();
                    answer(if all.len() > 1 { all.remove(0) } else { all[0] })
                }
                ("systemctl", ["show", ..]) => answer(self.unit),
                ("systemd-run", [unit, ..])
                    if self.no_unit && unit.contains("kinolune-replace-") =>
                {
                    Ran {
                        err: Some(Error::new("exit status 1")),
                        ..ran
                    }
                }
                _ => ran,
            }
        }
    }

    #[test]
    fn says_yes_only_when_it_began() {
        const NEVER: &str = "Never started";
        const CANCELED: &str = "Started on 25.Dec 19:20:11, canceled on 25.Dec 19:20:12 at 0.0%, 0 write errs, 0 uncorr. read errs";
        const OLD: &str = "Started on 01.Dec 10:00:00, finished on 01.Dec 11:00:00, 0 write errs, 0 uncorr. read errs";
        const NEW: &str = "Started on 25.Dec 10:00:00, finished on 25.Dec 11:00:00, 0 write errs, 0 uncorr. read errs";
        const ACTIVE: &str = "ActiveState=active\nExecMainStatus=\n";
        const INACTIVE: &str = "ActiveState=inactive\nExecMainStatus=\n";
        const FAILED: &str = "ActiveState=failed\nExecMainStatus=\n";
        const FULL: &str = "ActiveState=failed\nExecMainStatus=28\n";
        for (name, status, unit, want) in [
            ("runs", vec![NEVER, NEVER, NEVER, GOES_ON], ACTIVE, ""),
            ("done before we looked", vec![OLD, NEW], INACTIVE, ""),
            (
                "cut off at once",
                vec![NEVER, NEVER, CANCELED],
                FAILED,
                "did not start",
            ),
            (
                "cut off",
                vec![NEVER, CANCELED],
                FAILED,
                "was cut off: Started on 25.Dec",
            ),
            (
                "refused, asked again",
                vec![NEVER, NEVER, CANCELED, CANCELED, GOES_ON],
                ACTIVE,
                "",
            ),
            (
                "too full",
                vec![NEVER, CANCELED],
                FULL,
                "too little free space",
            ),
            (
                "again after a cut-off",
                vec![CANCELED, CANCELED, CANCELED, GOES_ON],
                ACTIVE,
                "",
            ),
            ("btrfs refuses", vec![NEVER], FAILED, "did not start"),
            ("systemd refuses", vec![NEVER], "", "was not started"),
            ("nothing ever begins", vec![NEVER], ACTIVE, "does not say"),
            (
                "an old one, nothing more",
                vec![OLD],
                INACTIVE,
                "does not say",
            ),
        ] {
            let (_dir, p) = paths();
            let pool = mirror_pool(&p);
            let run = Play {
                fake: Fake::new(&[("btrfs filesystem show", &lost_disk())]),
                status: RefCell::new(status),
                unit,
                no_unit: unit.is_empty(),
            };
            let done = replace(
                Ctx {
                    run: &run,
                    paths: &p,
                },
                &pool,
                "/dev/sdg",
            );
            match (done, want) {
                (Ok(()), "") => {}
                (Err(e), want) if !want.is_empty() => {
                    assert!(e.to_string().contains(want), "{name}: {e}")
                }
                (done, _) => panic!("{name}: {done:?}"),
            }
            // In a unit of its own, in the foreground there: not a child of ours.
            let started = "systemd-run --unit=kinolune-replace-mirror.service --service-type=exec --expand-environment=no";
            assert_eq!(run.fake.count(started), 1, "{name}");
            let direct = run
                .fake
                .ran
                .borrow()
                .iter()
                .any(|l| l.starts_with("btrfs replace start"));
            assert!(!direct, "{name}");
        }
    }

    #[test]
    fn replaces_the_missing_devid() {
        let (_dir, p) = paths();
        let pool = mirror_pool(&p);
        let run = Fake::new(&[
            ("btrfs filesystem show", &lost_disk()),
            ("btrfs replace status", GOES_ON),
        ]);
        replace(
            Ctx {
                run: &run,
                paths: &p,
            },
            &pool,
            "/dev/sdf",
        )
        .unwrap();
        assert_eq!(run.count("wipefs -a /dev/sdf"), 1);
        let (mnt, mark) = (p.pool("mirror"), p.check_mark("1a2b"));
        assert_eq!(
            run.count(&format!(
                " kinolune-pool {mnt} 1a2b raid1 raid1 2 /dev/sdf  {mark}"
            )),
            1
        );

        let whole = Fake::new(&[("btrfs filesystem show", SHOW_TWO)]);
        assert!(
            replace(
                Ctx {
                    run: &whole,
                    paths: &p
                },
                &pool,
                "/dev/sdf"
            )
            .is_err()
        );
        assert_eq!(whole.count("wipefs"), 0);
    }

    /// Answers `btrfs filesystem show` as btrfs-progs 6.19 does for a mirror
    /// without its first disk: unmounted, the missing devid is not listed.
    struct Lost(Fake);

    impl Runner for Lost {
        fn run(&self, name: &str, args: &[&str]) -> Ran {
            assert_ne!(name, "mount", "mounted where only this program sees it"); // BUG-396
            let ran = self.0.run(name, args);
            if (name, args[0]) != ("btrfs", "filesystem") {
                return ran;
            }
            let (first, last) = match self.0.count(" mount -o degraded") {
                0 => ("", "\t*** Some devices missing\n"),
                _ => ("\tdevid    1 size 0 used 0 path  MISSING\n", ""),
            };
            answer(format!(
                "Label: 'kinolune-mirror'  uuid: 1a2b\n\tTotal devices 2 FS bytes used 160.00KiB\n{first}\tdevid    2 size 8.00GiB used 1.53GiB path /dev/sdf\n{last}"
            ))
        }
    }

    /// BUG-358: the pool did not come up without its disk; it is mounted
    /// degraded first, and only then btrfs tells which devid to replace.
    #[test]
    fn mounts_the_pool_degraded_first() {
        let (_dir, p) = paths();
        let p = p.with_exists(|_, dev| dev.starts_with("/dev/"));
        let pool = mirror_pool(&p);
        let (mnt, media) = (p.pool("mirror"), p.media_of("mirror"));
        let versions = format!("{media}/.snapshots");
        for (dir, unit) in [
            (
                &media,
                format!(
                    "[Mount]\nWhat=/dev/disk/by-uuid/1a2b\nWhere={media}\nType=btrfs\nOptions=subvol=media,noatime\n"
                ),
            ),
            (
                &versions,
                format!(
                    "[Mount]\nWhat={mnt}/snapshots/media\nWhere={versions}\nType=none\nOptions=bind,ro\n"
                ),
            ),
        ] {
            fs::write(p.unit_path(dir), unit).unwrap();
        }
        let run = Lost(Fake::new(&[("btrfs replace status", GOES_ON)]));
        replace(
            Ctx {
                run: &run,
                paths: &p,
            },
            &pool,
            "/dev/sdg",
        )
        .unwrap();
        let all = run.0.ran.borrow().join("\n");
        let steps = [
            format!(
                "mount -o degraded,subvolid=5,compress=zstd:1,noatime,x-systemd.device-bound=no /dev/sdf {mnt}\n"
            ),
            format!(" mount -o subvol=media,noatime UUID=1a2b {media}\n"),
            format!(" mount -o bind,ro {mnt}/snapshots/media {versions}\n"),
            format!(" kinolune-pool {mnt} 1a2b raid1 raid1 1 /dev/sdg"),
        ];
        let at: Vec<_> = steps
            .iter()
            .map(|s| all.find(s).unwrap_or_else(|| panic!("{s} in {all}")))
            .collect();
        assert!(at.is_sorted(), "{all}");
        assert!(!all.contains("systemctl start"));
    }
}
