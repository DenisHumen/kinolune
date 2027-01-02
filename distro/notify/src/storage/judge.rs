// SPDX-License-Identifier: MPL-2.0

//! Whether a pool that is not mounted may be mounted, and from which disk.

use std::collections::{BTreeMap, BTreeSet};

use super::{Ctx, numbers_after};

/// Why a pool that is not mounted stays so.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Problem {
    /// A disk is not there: replace it.
    Missing,
    /// Two disks say they are the same one, equally new.
    TwoSame,
    /// A disk holds older data and nothing says why.
    Age,
    /// btrfs does not mount it, or its records cannot be read.
    Refused,
}

/// What the superblock of a disk says about itself.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct Member {
    dev: String,
    /// 0: the target of a replacement that has not ended.
    devid: u64,
    /// Grows with every commit: the disk with the highest one is up to date.
    generation: u64,
    /// Disks the pool has.
    total: usize,
    /// A mount writes: it plays back what a power cut left.
    log: bool,
}

/// What the up to date disk remembers of the others.
#[derive(Debug, Default)]
struct History {
    /// Disks that had errors: such a disk dropped out.
    errors: BTreeSet<u64>,
    /// The disk an unfinished replacement was to replace; 0: none.
    replace_from: u64,
    /// The pool wrote without a disk since this generation; 0: no.
    alone: u64,
}

/// A verdict on a pool that is not mounted.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Verdict {
    /// Do not mount.
    pub problem: Option<Problem>,
    /// An up to date disk of the pool.
    pub mount: String,
    /// A disk holds older data: compare both copies afterwards.
    pub check: bool,
    /// An unfinished replacement whose new disk cannot be used.
    pub cancel: bool,
    /// With [`Problem::Missing`]: only one disk is not there and the others
    /// are clear: from `mount` the pool opens for reading (BUG-421).
    pub one: bool,
    /// The generation of `mount`.
    pub generation: u64,
    /// Even a mount for reading writes ([`Member::log`]).
    pub write: bool,
}

impl From<Problem> for Verdict {
    fn from(problem: Problem) -> Self {
        Self {
            problem: Some(problem),
            ..Self::default()
        }
    }
}

/// Only reads; everything that is not clear is a reason to leave the pool
/// alone.
fn judge(disks: &[Member], h: &History) -> Verdict {
    let target = disks.iter().any(|d| d.devid == 0);
    let mut by_id = BTreeMap::<u64, Vec<&Member>>::new();
    let mut newest: Option<&Member> = None;
    for d in disks.iter().filter(|d| d.devid != 0) {
        by_id.entry(d.devid).or_default().push(d);
        if d.generation > newest.map_or(0, |n| n.generation) {
            newest = Some(d);
        }
    }
    let Some(newest) = newest else {
        return Problem::Refused.into();
    };
    // A power cut right after a disk was taken out (DIST-046): it still names
    // itself a disk of the pool, only as it was a moment before.
    let up_to_date = |same: &[&Member]| same.iter().any(|d| d.generation == newest.generation);
    let behind = by_id.values().filter(|same| !up_to_date(same)).count();
    if by_id.len() > newest.total && by_id.len() - newest.total == behind {
        by_id.retain(|_, same| up_to_date(same));
    }
    let mut check = false;
    for (id, same) in &mut by_id {
        // Of several, the others were replaced earlier and are still here.
        same.sort_by_key(|d| std::cmp::Reverse(d.generation));
        let generation = same[0].generation;
        if same.get(1).is_some_and(|d| d.generation == generation) {
            return Problem::TwoSame.into();
        }
        // One commit is what a power cut leaves; more needs a reason.
        let reason = newest.generation - generation <= 1
            || h.errors.contains(id)
            || h.replace_from == *id
            || h.alone != 0 && generation + 1 >= h.alone;
        if !reason {
            return Problem::Age.into();
        }
        check |= generation != newest.generation;
    }
    let found = Verdict {
        mount: newest.dev.clone(),
        generation: newest.generation,
        ..Verdict::default()
    };
    if by_id.len() != newest.total {
        if by_id.len() + 1 == newest.total && !target && h.replace_from == 0 && !check {
            return Verdict {
                problem: Some(Problem::Missing),
                one: true,
                write: newest.log,
                ..found
            };
        }
        return Problem::Missing.into();
    }
    let cut_off = h.replace_from != 0;
    Verdict {
        check: check || cut_off,
        // With its new disk btrfs goes on by itself.
        cancel: cut_off && !target,
        ..found
    }
}

/// Reads `btrfs inspect-internal dump-super` of `dev`.
fn parse_super(dev: &str, uuid: &str, out: &str) -> Option<Member> {
    let field = |name: &str| {
        let mut all = out.lines().filter_map(|l| {
            let mut words = l.split_whitespace();
            (l.starts_with(name) && words.next() == Some(name)).then(|| words.next())
        });
        all.next_back().flatten()
    };
    (field("fsid")? == uuid).then_some(())?;
    Some(Member {
        dev: dev.into(),
        devid: field("dev_item.devid")?.parse().ok()?,
        generation: field("generation")?.parse().ok()?,
        total: field("num_devices")?.parse().ok()?,
        log: field("log_root").is_some_and(|log| log != "0"),
    })
}

/// Reads `btrfs inspect-internal dump-tree -t dev` of a disk.
fn parse_history(out: &str) -> History {
    let mut h = History::default();
    let lines: Vec<_> = out.lines().collect();
    for (i, l) in lines.iter().enumerate() {
        let after = |n: usize| lines.get(i + n).copied().unwrap_or_default();
        if let Some(id) = numbers_after(l, "key (DEV_STATS PERSISTENT_ITEM ").next() {
            let stats = after(3);
            let bad = [
                "write_errs ",
                "read_errs ",
                "flush_errs ",
                "corruption_errs ",
            ]
            .iter()
            .any(|k| numbers_after(stats, k).any(|n| n != 0));
            if bad && id != 0 {
                h.errors.insert(id);
            }
        } else if l.contains("key (0 DEV_REPLACE 0)") {
            let state = after(2).trim_start();
            if state.starts_with("state STARTED") || state.starts_with("state SUSPENDED") {
                h.replace_from = numbers_after(after(1), "src devid ").next().unwrap_or(0);
            }
        }
    }
    h
}

/// Reads what all disks with the filesystem `uuid` say. Nothing is mounted
/// and nothing is written.
pub fn look(ctx: Ctx, uuid: &str) -> Verdict {
    let tag = format!("UUID={uuid}");
    let blkid = ["-c", "/dev/null", "-t", &tag, "-o", "device"];
    let found = ctx.run.run("blkid", &blkid).out;
    let inspect = |args: &[&str]| {
        let all = [&["inspect-internal"], args].concat();
        ctx.run.run("btrfs", &all).ok().ok()
    };
    let mut disks = Vec::new();
    for dev in found.split_whitespace() {
        let member = inspect(&["dump-super", dev]).and_then(|out| parse_super(dev, uuid, &out));
        let Some(member) = member else {
            return Problem::Refused.into();
        };
        disks.push(member);
    }
    let ours = disks.iter().filter(|d| d.devid != 0 && d.generation > 0);
    let Some(newest) = ours.rev().max_by_key(|d| d.generation) else {
        return Problem::Missing.into();
    };
    let Some(tree) = inspect(&["dump-tree", "-t", "dev", &newest.dev]) else {
        return Problem::Refused.into();
    };
    let history = History {
        alone: ctx.paths.alone(uuid),
        ..parse_history(&tree)
    };
    judge(&disks, &history)
}

#[cfg(test)]
mod tests {
    use super::{
        super::{
            health::{State, status},
            mounts::bring_up,
            tests::paths,
        },
        *,
    };
    use crate::{files, run::tests::Fake};

    const FSID: &str = "883e6f37-21af-4df5-bb95-a2816216a869";

    // As btrfs-progs 7.1 prints them for a pool whose replacement was cut off
    // by a restart, after which the disk that had dropped out was there again.
    const SUPER: &str = "superblock: bytenr=65536, device=/dev/sdc
---------------------------------------------------------
csum			0x5a1f2c33 [match]
magic			_BHRfS_M [match]
fsid			883e6f37-21af-4df5-bb95-a2816216a869
metadata_uuid		00000000-0000-0000-0000-000000000000
generation		2775
log_root		0
num_devices		2
cache_generation	0
dev_item.uuid		8f236d67-4f73-423d-b4e2-875f7976b320
dev_item.fsid		883e6f37-21af-4df5-bb95-a2816216a869 [match]
dev_item.devid		1
dev_item.generation	0
";

    const TREE: &str = "	item 0 key (DEV_STATS PERSISTENT_ITEM 0) itemoff 16243 itemsize 40
		persistent item objectid DEV_STATS offset 0
		device stats
		write_errs 0 read_errs 0 flush_errs 0 corruption_errs 0 generation 0
	item 1 key (DEV_STATS PERSISTENT_ITEM 1) itemoff 16203 itemsize 40
		persistent item objectid DEV_STATS offset 1
		device stats
		write_errs 0 read_errs 0 flush_errs 0 corruption_errs 0 generation 0
	item 2 key (DEV_STATS PERSISTENT_ITEM 2) itemoff 16163 itemsize 40
		persistent item objectid DEV_STATS offset 2
		device stats
		write_errs 45746 read_errs 45830 flush_errs 0 corruption_errs 0 generation 0
	item 3 key (0 DEV_REPLACE 0) itemoff 16091 itemsize 72
		src devid 2 cursor left 1351614464 cursor right 1351614464 mode ALWAYS
		state STARTED write errors 0 uncorrectable read errors 0
";

    fn disk(name: &str, devid: u64, generation: u64, total: usize) -> Member {
        Member {
            dev: format!("/dev/{name}"),
            devid,
            generation,
            total,
            log: false,
        }
    }

    fn logged(m: Member) -> Member {
        Member { log: true, ..m }
    }

    #[test]
    fn disks_speak_for_themselves() {
        assert_eq!(
            parse_super("/dev/sdc", FSID, SUPER),
            Some(disk("sdc", 1, 2775, 2))
        );
        assert_eq!(parse_super("/dev/sdc", "another", SUPER), None);
        let no = "ERROR: bad magic on superblock on /dev/sda at 65536";
        assert_eq!(parse_super("/dev/sda", FSID, no), None);
        let h = parse_history(TREE);
        assert_eq!((h.replace_from, h.errors), (2, BTreeSet::from([2])));
        assert_eq!(
            parse_history(&TREE.replace("STARTED", "FINISHED")).replace_from,
            0
        );
    }

    #[test]
    fn verdicts() {
        let (a, b) = (|| disk("sda", 1, 100, 2), || disk("sdb", 2, 100, 2));
        let older = |name, devid, generation| disk(name, devid, generation, 2);
        let mount = |dev: &str| Verdict {
            mount: dev.into(),
            generation: 100,
            ..Verdict::default()
        };
        let checked = |dev| Verdict {
            check: true,
            ..mount(dev)
        };
        let one = |dev| Verdict {
            problem: Some(Problem::Missing),
            one: true,
            ..mount(dev)
        };
        let none = History::default;
        let alone = |alone| History { alone, ..none() };
        let cut_off = || History {
            replace_from: 2,
            ..none()
        };
        for (name, disks, h, want) in [
            ("whole", vec![a(), b()], none(), mount("/dev/sda")),
            (
                "the replaced disk is still in the machine",
                vec![older("sdc", 1, 60), a(), b()],
                none(),
                mount("/dev/sda"),
            ),
            (
                "whatever the order",
                vec![b(), a(), older("sdc", 1, 60)],
                none(),
                mount("/dev/sdb"),
            ),
            ("a disk is missing", vec![b()], none(), one("/dev/sdb")),
            (
                "a disk is missing after a power cut",
                vec![logged(b())],
                none(),
                Verdict {
                    write: true,
                    ..one("/dev/sdb")
                },
            ),
            (
                "two disks are missing",
                vec![disk("sdb", 2, 100, 3)],
                none(),
                Problem::Missing.into(),
            ),
            (
                "one is missing, another is older",
                vec![disk("sda", 1, 100, 3), disk("sdb", 2, 99, 3)],
                none(),
                Problem::Missing.into(),
            ),
            (
                "came back, the pool had written without it",
                vec![a(), older("sdb", 2, 90)],
                alone(91),
                checked("/dev/sda"),
            ),
            (
                "came back older than it was when it went",
                vec![a(), older("sdb", 2, 90)],
                alone(92),
                Problem::Age.into(),
            ),
            (
                "a disk is missing, its predecessor is there",
                vec![older("sdc", 1, 60), b()],
                none(),
                Problem::Age.into(),
            ),
            (
                "two claim to be the same",
                vec![a(), older("sdc", 1, 100), b()],
                none(),
                Problem::TwoSame.into(),
            ),
            (
                "a power cut",
                vec![a(), older("sdb", 2, 99)],
                none(),
                checked("/dev/sda"),
            ),
            (
                "older without a reason",
                vec![a(), older("sdb", 2, 90)],
                none(),
                Problem::Age.into(),
            ),
            (
                "dropped out, came back",
                vec![a(), older("sdb", 2, 90)],
                History {
                    errors: BTreeSet::from([2]),
                    ..none()
                },
                checked("/dev/sda"),
            ),
            (
                "cut off, the new disk is not usable",
                vec![a(), older("sdb", 2, 97)],
                cut_off(),
                Verdict {
                    cancel: true,
                    ..checked("/dev/sda")
                },
            ),
            (
                "cut off, btrfs can go on",
                vec![a(), older("sdb", 2, 97), disk("sdc", 0, 100, 2)],
                cut_off(),
                checked("/dev/sda"),
            ),
            (
                "cut off, the disk to replace is gone",
                vec![a(), disk("sdc", 0, 100, 2)],
                cut_off(),
                Problem::Missing.into(),
            ),
            (
                "just taken out when the power went",
                vec![a(), b(), older("sdc", 3, 99)],
                none(),
                mount("/dev/sda"),
            ),
            ("nothing to read", vec![], none(), Problem::Refused.into()),
        ] {
            assert_eq!(judge(&disks, &h), want, "{name}");
        }
    }

    /// Answers for the disks that are in a machine.
    fn machine(disks: &[Member], tree: &str) -> Fake {
        let all: Vec<_> = disks.iter().map(|d| d.dev.as_str()).collect();
        let run = Fake::new(&[
            ("blkid", &all.join("\n")),
            ("btrfs inspect-internal dump-tree", tree),
            (
                "btrfs filesystem show",
                super::super::health::tests::SHOW_TWO,
            ),
        ]);
        for d in disks {
            run.say(
                &format!("btrfs inspect-internal dump-super {}", d.dev),
                &format!(
                    "fsid\t\t1a2b\ngeneration\t{}\nlog_root\t{}\nnum_devices\t{}\ndev_item.devid\t{}\n",
                    d.generation,
                    if d.log { 30_408_704 } else { 0 },
                    d.total,
                    d.devid
                ),
            );
        }
        run
    }

    /// A pool that nobody can open is never whole, whatever its disks say, and
    /// what is not clear is not mounted.
    #[test]
    fn not_mounted_is_never_ok() {
        let a = || disk("sde", 1, 100, 2);
        let b = || disk("sdf", 2, 100, 2);
        for (name, disks, tree, problem, mounts, check) in [
            (
                "systemd took the name of a replaced disk",
                vec![disk("sdg", 1, 50, 2), a(), b()],
                "",
                None,
                "/dev/sde",
                false,
            ),
            (
                "cut off by a restart",
                vec![disk("sdf", 2, 97, 2), a()],
                TREE,
                None,
                "/dev/sde",
                true,
            ),
            (
                "two claim to be the same",
                vec![a(), disk("sdg", 1, 100, 2), b()],
                "",
                Some(Problem::TwoSame),
                "",
                false,
            ),
            (
                "older, no reason known",
                vec![a(), disk("sdf", 2, 50, 2)],
                "",
                Some(Problem::Age),
                "",
                false,
            ),
            (
                "a disk is not there",
                vec![a()],
                "",
                Some(Problem::Missing),
                "degraded,ro,",
                false,
            ),
            (
                "not there after a power cut",
                vec![logged(a())],
                "",
                Some(Problem::Missing),
                "degraded,ro,",
                true,
            ),
            (
                "two are not there",
                vec![disk("sde", 1, 100, 3)],
                "",
                Some(Problem::Missing),
                "",
                false,
            ),
        ] {
            let run = machine(&disks, tree);
            let (_dir, p) = paths();
            p.add_pool("mirror", "1a2b", "btrfs raid1/raid1", "");
            let ctx = Ctx {
                run: &run,
                paths: &p,
            };
            let pool = p.info("mirror");
            assert_eq!(status(ctx, &pool).state, State::Down, "{name}");
            assert_eq!(look(ctx, "1a2b").problem, problem, "{name}");
            let _ = bring_up(ctx, &pool);
            if mounts.is_empty() {
                assert_eq!(run.count("mount "), 0, "{name}");
            } else {
                assert_eq!(
                    run.count(&format!(" {mounts}")).min(1),
                    1,
                    "{name}: {:?}",
                    run.ran
                );
                assert_eq!(
                    run.ran
                        .borrow()
                        .iter()
                        .filter(|l| l.starts_with("mount -o "))
                        .count(),
                    1,
                    "{name}"
                );
            }
            assert_eq!(files::exists(p.check_mark("1a2b")), check, "{name}");
            for bad in ["wipefs", "device scan --forget", "device remove", "mkfs"] {
                assert_eq!(run.count(bad), 0, "{name}: {bad}");
            }
        }
    }
}
