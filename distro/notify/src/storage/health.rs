// SPDX-License-Identifier: MPL-2.0

//! How a pool is doing (DIST-017): what btrfs or mdadm say about its disks.

use std::{collections::HashMap, fmt};

use super::{Change, Ctx, Pool, Profiles, count, mounts::read_only, numbers_after};
use crate::{files, run::kernel_name, sys};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    Ok,
    Degraded,
    Rebuilding,
    Unknown,
    /// Both copies are compared, one may be older.
    Checking,
    /// All disks are there, but it is not mounted.
    Down,
    /// Its disks or its protection are being changed (DIST-046).
    Changing,
}

impl fmt::Display for State {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Ok => "ok",
            Self::Degraded => "degraded",
            Self::Rebuilding => "rebuilding",
            Self::Unknown => "unknown",
            Self::Checking => "checking",
            Self::Down => "down",
            Self::Changing => "changing",
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MemberState {
    Ok,
    Failed,
    Missing,
    Rebuilding,
    Spare,
}

/// A disk of a pool.
#[derive(Debug, Clone)]
pub struct Member {
    /// "" when it is gone.
    pub device: String,
    /// btrfs' number of it, what `btrfs replace` takes; 0 in an array.
    pub devid: u64,
    pub state: MemberState,
}

impl Member {
    fn missing() -> Self {
        Self {
            device: String::new(),
            devid: 0,
            state: MemberState::Missing,
        }
    }
}

#[derive(Debug, Clone)]
pub struct Health {
    pub state: State,
    /// All disks are there, but part of the pool lies on one of them only.
    /// btrfs writes so while a disk is missing, and a replacement does not
    /// change it; [`super::mirror`] does (BUG-396).
    pub one_copy: bool,
    /// A disk was missing when the pool was mounted: its files can be read,
    /// nothing can be written until the disk is replaced (BUG-421).
    pub read_only: bool,
    /// The change that is under way.
    pub change: Option<Change>,
    pub members: Vec<Member>,
}

impl Health {
    fn new(state: State, members: Vec<Member>) -> Self {
        Self {
            state,
            one_copy: false,
            read_only: false,
            change: None,
            members,
        }
    }

    /// A pool whose disks are all there while part of it is not stored as it
    /// should be. `balance` is `btrfs balance status`.
    fn set_one_copy(&mut self, balance: &str) {
        if self.state == State::Ok {
            self.one_copy = true;
            self.state = if balance.contains("is running") {
                State::Rebuilding
            } else {
                State::Degraded
            };
        }
    }
}

/// Reads the array `md` (md127) from sysfs.
fn md_health(sys_block: &str, md: &str) -> Health {
    let dir = format!("{sys_block}/{md}/md");
    let read = |name: &str| {
        let text = files::text(&format!("{dir}/{name}")).unwrap_or_default();
        text.trim().to_string()
    };
    if read("array_state").is_empty() {
        return Health::new(State::Unknown, Vec::new());
    }
    let mut members: Vec<_> = files::names(&dir)
        .iter()
        .filter_map(|name| {
            let dev = name.strip_prefix("dev-")?;
            let state = read(&format!("{name}/state"));
            let in_sync = state.contains("in_sync");
            Some(Member {
                device: format!("/dev/{dev}"),
                devid: 0,
                state: if state.contains("faulty") {
                    MemberState::Failed
                } else if in_sync {
                    MemberState::Ok
                } else if state.contains("spare") {
                    MemberState::Rebuilding
                } else {
                    MemberState::Spare
                },
            })
        })
        .collect();
    let degraded: usize = read("degraded").parse().unwrap_or(0);
    let failed = members
        .iter()
        .filter(|m| m.state == MemberState::Failed)
        .count();
    members.extend((failed..degraded).map(|_| Member::missing()));
    let action = read("sync_action");
    let state = if action == "recover" || degraded > 0 && matches!(&*action, "resync" | "reshape") {
        State::Rebuilding
    } else {
        // "spare" alone: the disk waits, nothing fills it.
        for m in &mut members {
            if m.state == MemberState::Rebuilding {
                m.state = MemberState::Spare;
            }
        }
        if degraded > 0 {
            State::Degraded
        } else {
            State::Ok
        }
    };
    Health::new(state, members)
}

/// `btrfs replace status` tells of a running replacement. It also prints how
/// far a canceled or suspended one came, in other words.
pub fn is_replacing(status: &str) -> bool {
    status
        .match_indices("% done")
        .any(|(at, _)| status[..at].ends_with(|c: char| c.is_ascii_digit() || c == '.'))
}

/// Reads `btrfs filesystem show`, `btrfs device stats` and `btrfs replace
/// status -1` of a pool. A device whose path is gone from /dev (`exists`) or
/// that btrfs marks missing is missing. While a disk is replaced btrfs lists
/// the new one as devid 0.
fn btrfs_health(show: &str, stats: &str, replace: &str, exists: &dyn Fn(&str) -> bool) -> Health {
    let mut errors = HashMap::<&str, u64>::new();
    for l in stats.lines() {
        // [/dev/sda].write_io_errs    0
        let Some((dev, rest)) = l.strip_prefix('[').and_then(|l| l.split_once("].")) else {
            continue;
        };
        let mut words = rest.split_whitespace();
        if let (Some(kind), Some(n)) = (words.next(), words.next().and_then(count))
            && kind.ends_with("_errs")
            && kind != "generation_errs"
        {
            let sum = errors.entry(dev).or_default();
            *sum = sum.saturating_add(n);
        }
    }
    let replacing = is_replacing(replace);
    let (mut members, mut seen) = (Vec::new(), 0);
    for (devid, path) in show.lines().filter_map(device_line) {
        let device = path.split_whitespace().next().unwrap_or_default();
        let gone = path.contains("MISSING") || device.starts_with('<') || !exists(device);
        seen += 1; // btrfs counts both lines of devid 0 in "Total devices"
        let state = match devid {
            0 if replacing && !gone => MemberState::Rebuilding,
            0 => continue,
            _ if gone => MemberState::Missing,
            _ if errors.get(device).is_some_and(|n| *n > 0) => MemberState::Failed,
            _ => MemberState::Ok,
        };
        members.push(Member {
            device: if gone { String::new() } else { device.into() },
            devid,
            state,
        });
    }
    let total = numbers_after(show, "Total devices ").next().unwrap_or(0);
    members.extend((seen..total).map(|_| Member::missing()));
    let state = if replacing {
        State::Rebuilding
    } else if members.iter().all(|m| m.state == MemberState::Ok) {
        State::Ok
    } else {
        State::Degraded
    };
    Health::new(state, members)
}

/// `devid    1 size 8.00GiB used 1.53GiB path /dev/sdd`: the number, and
/// everything after "path".
fn device_line(l: &str) -> Option<(u64, &str)> {
    let (id, rest) = l
        .trim()
        .strip_prefix("devid")?
        .trim_start()
        .split_once(' ')?;
    let (_, path) = rest.split_once("path ")?;
    Some((id.parse().ok()?, path.trim()))
}

/// Everything in the pool is stored the way its layout says. `df` is `btrfs
/// filesystem df`. An empty group of another kind counts as well: the next
/// files go there.
fn in_layout(df: &str, want: Profiles) -> bool {
    df.lines().all(|l| {
        // Data, RAID1: total=360.00MiB, used=337.45MiB
        let Some((group, rest)) = l.split_once(", ") else {
            return true;
        };
        let want = match group {
            "Data" => want.data,
            "System" | "Metadata" => want.meta,
            _ => return true,
        };
        let Some((kind, rest)) = rest.split_once(": total=") else {
            return true;
        };
        rest.starts_with("0.00B,") || kind.eq_ignore_ascii_case(want)
    })
}

/// How the pool is doing. Root: btrfs reads its devices through ioctls.
pub fn status(ctx: Ctx, pool: &Pool) -> Health {
    let mut h = of_disks(ctx, pool);
    let mnt = ctx.paths.pool(&pool.name);
    let mounted = sys::is_mount(mnt.as_ref());
    h.read_only = mounted && read_only(ctx.paths, &mnt);
    if h.read_only {
        // All disks may be there again: keep_mounted opens it as soon as
        // nobody has a file open.
        if h.state == State::Ok || h.one_copy {
            (h.state, h.one_copy) = (State::Degraded, false);
        }
    } else if !mounted {
        if h.state == State::Ok {
            // All disks are there, and yet nobody can open a file.
            h.state = State::Down;
        }
    } else if !pool.uuid.is_empty() {
        if let Some(mark) = files::text(&ctx.paths.check_mark(&pool.uuid)) {
            if mark.starts_with("failed") {
                h.state = State::Degraded;
            } else if h.state == State::Ok {
                h.state = State::Checking;
            }
        }
        h.change = Change::load(ctx.paths, pool);
        if h.change.is_some() && h.state == State::Ok {
            h.state = State::Changing;
        }
    }
    h
}

/// The health as the disks tell it, whatever else goes on with the pool.
pub fn of_disks(ctx: Ctx, pool: &Pool) -> Health {
    let md = kernel_name(&format!("/dev/md/{}", pool.name));
    if !md.is_empty() {
        return md_health(&ctx.paths.sys_block, &md);
    }
    let mnt = ctx.paths.pool(&pool.name);
    let mounted = sys::is_mount(mnt.as_ref());
    // By UUID: a pool that lost a disk at boot is not mounted, and its mount
    // point would show the filesystem under it.
    let target = if pool.uuid.is_empty() {
        &mnt
    } else {
        &pool.uuid
    };
    let btrfs = |args: &[&str]| ctx.run.run("btrfs", args);
    let replacement = || match mounted {
        true => btrfs(&["replace", "status", "-1", &mnt]).out,
        false => String::new(),
    };
    let show = || btrfs(&["filesystem", "show", target]).ok();
    let was_replacing = is_replacing(&replacement());
    let mut all = show();
    let replace = replacement();
    if was_replacing && !is_replacing(&replace) && all.is_ok() {
        // It ended between the two answers: the list of disks is the old one,
        // and a pool that is whole would be called degraded.
        all = show();
    }
    let Ok(all) = all else {
        return Health::new(State::Unknown, Vec::new());
    };
    let stats = match mounted {
        true => btrfs(&["device", "stats", &mnt]).out,
        false => String::new(),
    };
    let mut h = btrfs_health(&all, &stats, &replace, &|dev| {
        (ctx.paths.exists)(ctx.paths, dev)
    });
    // While its protection is being changed it is stored both ways.
    if mounted
        && let Some(want) = pool.profiles()
        && let Ok(df) = btrfs(&["filesystem", "df", &mnt]).ok()
        && Change::load(ctx.paths, pool).is_none()
        && !in_layout(&df, want)
    {
        // Its exit status says only whether one runs.
        h.set_one_copy(&btrfs(&["balance", "status", &mnt]).out);
    }
    h
}

#[cfg(test)]
pub mod tests {
    use std::fs;

    use MemberState::{Failed, Missing, Rebuilding, Spare};

    use super::{super::tests::paths, *};
    use crate::run::tests::Fake;

    fn states(h: &Health) -> Vec<MemberState> {
        h.members.iter().map(|m| m.state).collect()
    }

    #[test]
    fn arrays() {
        const OK: MemberState = MemberState::Ok;
        let look = |degraded: &str, action: &str, disks: &[(&str, &str)]| {
            let dir = tempfile::tempdir().unwrap();
            let md = dir.path().join("md127/md");
            fs::create_dir_all(&md).unwrap();
            for (name, text) in [
                ("array_state", "clean"),
                ("degraded", degraded),
                ("sync_action", action),
            ] {
                fs::write(md.join(name), format!("{text}\n")).unwrap();
            }
            for (name, state) in disks {
                fs::create_dir(md.join(format!("dev-{name}"))).unwrap();
                fs::write(md.join(format!("dev-{name}/state")), format!("{state}\n")).unwrap();
            }
            let h = md_health(dir.path().to_str().unwrap(), "md127");
            (h.state, states(&h))
        };
        let (a, b, c) = (("sda", "in_sync"), ("sdb", "in_sync"), ("sdc", "in_sync"));
        assert_eq!(look("0", "idle", &[a, b, c]), (State::Ok, vec![OK; 3]));
        // A disk pulled out: the kernel drops it, one slot is missing.
        assert_eq!(
            look("1", "idle", &[a, c]),
            (State::Degraded, vec![OK, OK, Missing])
        );
        assert_eq!(
            look("1", "idle", &[a, ("sdb", "faulty"), c]),
            (State::Degraded, vec![OK, Failed, OK])
        );
        assert_eq!(
            look("1", "recover", &[a, c, ("sdd", "spare")]),
            (State::Rebuilding, vec![OK, OK, Rebuilding, Missing])
        );
        // The new disk is in, but nothing fills it: no word about a rebuild.
        assert_eq!(
            look("1", "idle", &[a, c, ("sdd", "spare")]),
            (State::Degraded, vec![OK, OK, Spare, Missing])
        );
        // The first sync of a new array, and a check of a whole one.
        assert_eq!(look("0", "resync", &[a, b]).0, State::Ok);
        assert_eq!(look("1", "resync", &[a]).0, State::Rebuilding);
        assert_eq!(md_health("/nonexistent", "md127").state, State::Unknown);
    }

    pub const SHOW_TWO: &str = "Label: 'kinolune-mirror'  uuid: 1a2b
	Total devices 2 FS bytes used 1.00MiB
	devid    1 size 8.00GiB used 1.53GiB path /dev/sdd
	devid    2 size 8.00GiB used 1.53GiB path /dev/sde
";

    pub fn lost_disk() -> String {
        SHOW_TWO.replace("path /dev/sde", "path <missing disk> MISSING")
    }

    #[test]
    fn btrfs() {
        const OK: MemberState = MemberState::Ok;
        let look = |show: &str, stats: &str, replace: &str| {
            let h = btrfs_health(show, stats, replace, &|_| true);
            (h.state, states(&h))
        };
        let whole = (State::Ok, vec![OK, OK]);
        let none = "[/dev/sdd].write_io_errs    0\n[/dev/sde].write_io_errs    0\n";
        assert_eq!(look(SHOW_TWO, none, "Never started"), whole);
        // The disk is gone from /dev while mounted.
        let h = btrfs_health(SHOW_TWO, "", "Never started", &|dev| dev != "/dev/sde");
        assert_eq!(
            (h.state, h.members[1].state, h.members[1].devid),
            (State::Degraded, Missing, 2)
        );
        assert_eq!(
            (h.members[0].device.as_str(), h.members[1].device.as_str()),
            ("/dev/sdd", "")
        );
        // Mounted degraded at boot: btrfs lists one, says some are missing.
        let short = "Label: 'kinolune-mirror'\n\tTotal devices 2 FS bytes used 1.00MiB\n\tdevid    1 size 8.00GiB used 1.53GiB path /dev/sdd\n\t*** Some devices missing\n";
        assert_eq!(look(short, "", ""), (State::Degraded, vec![OK, Missing]));
        assert_eq!(
            look(&lost_disk(), "", ""),
            (State::Degraded, vec![OK, Missing])
        );
        let errors = "[/dev/sde].write_io_errs    12\n[/dev/sde].generation_errs 3\n";
        assert_eq!(
            look(SHOW_TWO, errors, ""),
            (State::Degraded, vec![OK, Failed])
        );
        let old = "[/dev/sde].generation_errs 3\n";
        assert_eq!(look(SHOW_TWO, old, ""), whole);
        let replace = "Started on 18.Dec 20:00:00, 37.5% done, 0 write errs, 0 uncorr. read errs";
        assert_eq!(look(SHOW_TWO, "", replace).0, State::Rebuilding);
        let finished = "Started on 18.Dec 20:00:00, finished on 18.Dec 20:05:00, 0 write errs, 0 uncorr. read errs";
        assert_eq!(look(SHOW_TWO, "", finished), whole);
    }

    /// BUG-874: this is asked every 5 minutes and must let the disks sleep.
    /// Only btrfs is asked, which knows; `blkid` reads every disk there is.
    #[test]
    fn disks_may_sleep() {
        let run = Fake::new(&[("btrfs filesystem show", SHOW_TWO)]);
        let (_dir, mut paths) = paths();
        paths.pools = String::new(); // so that /proc is a pool that is mounted
        let ctx = Ctx {
            run: &run,
            paths: &paths,
        };
        let pool = Pool {
            name: "proc".into(),
            layout: "btrfs raid1/raid1".into(),
            uuid: "1a2b".into(),
            mounted: true,
            ..Pool::default()
        };
        assert_eq!(status(ctx, &pool).state, State::Ok);
        let ran = run.ran.borrow();
        assert!(ran.iter().any(|l| l.starts_with("btrfs device stats")));
        assert!(ran.iter().all(|l| l.starts_with("btrfs ")), "{ran:?}");
    }

    /// BUG-396: "rebuilding" only while something rebuilds. The texts are those
    /// of btrfs-progs 7.1 on a mirror whose second disk is gone.
    #[test]
    fn cut_off_replacement() {
        for was in [
            "Started on 25.Dec 19:20:11, canceled on 25.Dec 19:20:12 at 0.0%, 0 write errs, 0 uncorr. read errs",
            "Started on 25.Dec 19:20:11, suspended on 25.Dec 19:20:12 at 41.3%, 0 write errs, 0 uncorr. read errs",
        ] {
            let state = |show: &str| btrfs_health(show, "", was, &|_| true).state;
            assert_eq!(state(&lost_disk()), State::Degraded, "{was}");
            // The pool is whole again: what was cut off once is history.
            assert_eq!(state(SHOW_TWO), State::Ok, "{was}");
        }
        // While it runs the new disk is devid 0, twice.
        let running = lost_disk().replace("Total devices 2", "Total devices 4")
            + "\tdevid    0 size 8.00GiB used 1.29GiB path /dev/sdg\n\tdevid    0 size 0 used 0 path  MISSING\n";
        let h = btrfs_health(
            &running,
            "",
            "12.5% done, 0 write errs, 0 uncorr. read errs",
            &|_| true,
        );
        assert_eq!(
            (h.state, states(&h)),
            (
                State::Rebuilding,
                vec![MemberState::Ok, Missing, Rebuilding]
            )
        );
    }

    // As btrfs-progs 7.1 prints it for a mirror whose disk was replaced after
    // files had been written without it: all disks are there, a part has no pair.
    const ONE_COPY: &str = "Data, single: total=532.00MiB, used=162.55MiB
Data, RAID1: total=360.00MiB, used=337.45MiB
System, single: total=32.00MiB, used=16.00KiB
System, RAID1: total=8.00MiB, used=0.00B
Metadata, single: total=128.00MiB, used=0.00B
Metadata, RAID1: total=120.00MiB, used=736.00KiB
GlobalReserve, single: total=5.75MiB, used=0.00B
";

    const MIRROR: &str = "Data, RAID1: total=763.00MiB, used=500.00MiB
System, RAID1: total=8.00MiB, used=16.00KiB
Metadata, RAID1: total=140.00MiB, used=800.00KiB
GlobalReserve, single: total=5.75MiB, used=0.00B
";

    #[test]
    fn one_copy_is_not_whole() {
        for (df, data, meta, want) in [
            (MIRROR, "raid1", "raid1", true),
            (ONE_COPY, "raid1", "raid1", false),
            // Enough to lose the pool.
            (
                "System, single: total=32.00MiB, used=16.00KiB\n",
                "raid1",
                "raid1",
                false,
            ),
            (
                "Data, RAID1: total=1.00GiB, used=1.00MiB\n",
                "raid1c3",
                "raid1c3",
                false,
            ),
            (
                "Data, single: total=8.00MiB, used=0.00B\nMetadata, RAID1: total=1.00GiB, used=1.00MiB\n",
                "single",
                "raid1",
                true,
            ),
            (
                &("Data, single: total=0.00B, used=0.00B\n".to_string() + MIRROR),
                "raid1",
                "raid1",
                true,
            ),
        ] {
            assert_eq!(
                in_layout(df, Profiles { data, meta }),
                want,
                "{data}/{meta}\n{df}"
            );
        }
        let look = |state, balance| {
            let mut h = Health::new(state, Vec::new());
            h.set_one_copy(balance);
            (h.state, h.one_copy)
        };
        assert_eq!(
            look(State::Ok, "No balance found on '/var/srv/pools/mirror'"),
            (State::Degraded, true)
        );
        let running = "Balance on '/var/srv/pools/mirror' is running\n3 out of about 11 chunks balanced (4 considered),  75% left\n";
        assert_eq!(look(State::Ok, running), (State::Rebuilding, true));
        // A missing disk comes first.
        assert_eq!(look(State::Degraded, ""), (State::Degraded, false));
    }
}
