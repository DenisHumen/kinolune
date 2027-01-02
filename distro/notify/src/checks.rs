// SPDX-License-Identifier: MPL-2.0

//! What the timers look at: room, pools, archives.

use std::{
    fs,
    time::{Duration, SystemTime},
};

use crate::{
    archive,
    error::{Errors, Kind, Result},
    files, log,
    notify::{CRITICAL, Notice, Store, WARNING, from_space},
    spare::Repair,
    storage::{
        Ctx, Health, Member, MemberState, Pool, State, mirror, reserve, resume_change, status,
    },
    sys, tasks,
};

pub struct Checks<'a> {
    ctx: Ctx<'a>,
    store: &'a Store,
    archives: archive::Paths,
    /// For stamps of what is done once an hour.
    stamps: &'static str,
}

impl<'a> Checks<'a> {
    pub fn new(ctx: Ctx<'a>, store: &'a Store) -> Self {
        Self {
            ctx,
            store,
            archives: archive::Paths::default(),
            stamps: "/run",
        }
    }

    /// /var, every pool and every archive against 85 % and 95 %.
    pub fn space(&self) -> Result<()> {
        let pools = self.ctx.paths.list().into_iter().filter(|p| p.mounted);
        let pools = pools.map(|p| self.ctx.paths.pool(&p.name));
        let archives = self.archives.list();
        let archives = archives.iter().map(|a| self.archives.mount(a));
        for path in ["/var".to_string()]
            .into_iter()
            .chain(pools)
            .chain(archives)
        {
            let Some(room) = sys::room(path.as_ref()).ok().filter(|r| r.total > 0) else {
                continue;
            };
            let used = 1.0 - room.free as f64 / room.total as f64;
            let event = from_space(&path, used, room.free);
            if event.add {
                self.store.raise(event.notice)?;
            } else {
                let _ = self.store.resolve(&event.resolve);
            }
        }
        Ok(())
    }

    pub fn health(&self) -> Result<()> {
        let mut errs = Errors::default();
        errs.add(self.pools());
        errs.add(self.archives());
        let history = tasks::Store::default();
        let repair = Repair {
            ctx: self.ctx,
            archives: &self.archives,
            notices: self.store,
            tasks: &history,
            settings: "/var/lib/alpha/disks.json".into(),
            lock: "/run/alpha-admin/users.lock".into(),
            links: "/dev/disk".into(),
            backups: "/var/lib/alpha/backup/targets".into(),
        };
        errs.add(repair.run());
        errs.done()
    }

    /// Notices pools that lost a disk and clears the notice once they are whole
    /// again (btrfs; arrays are watched by mdadm --monitor, whose rebuild event
    /// clears theirs).
    fn pools(&self) -> Result<()> {
        for pool in self.ctx.paths.list() {
            self.pool(&pool, &status(self.ctx, &pool))?;
        }
        Ok(())
    }

    fn pool(&self, pool: &Pool, h: &Health) -> Result<()> {
        let key = format!("raid:{}", pool.name);
        self.change(pool, h)?;
        match h.state {
            State::Changing => {
                let _ = self.store.resolve(&key);
                return Ok(());
            }
            _ if pool.layout.starts_with("mdadm") => return Ok(()),
            // The pages say it.
            State::Unknown | State::Down | State::Checking => return Ok(()),
            State::Ok => {
                let _ = self.store.resolve(&key);
                return self.reserve(pool);
            }
            State::Degraded | State::Rebuilding => {}
        }
        if h.read_only && h.members.iter().all(|m| m.state == MemberState::Ok) {
            return Ok(()); // the disk is back: the pool opens for writing in a moment
        }
        if h.one_copy {
            // No disk to replace: the system makes the second copy itself.
            if h.state == State::Degraded {
                self.mirror(pool);
            }
            return Ok(());
        }
        if h.state == State::Rebuilding {
            return Ok(()); // replacing: the notice stays until it is whole
        }
        let broken = |m: &&Member| m.state != MemberState::Ok && !m.device.is_empty();
        let named = h.members.iter().rfind(broken);
        let disk = named.map_or("", |m| &m.device);
        let params = [("array", pool.label()), ("disk", disk)];
        self.store
            .raise(Notice::new(key, "raid_degraded", CRITICAL, &params))
    }

    /// Goes on with a change of the disks or the protection that a restart or a
    /// dead disk has cut off, and tells the person when it has stopped
    /// (DIST-046).
    fn change(&self, pool: &Pool, h: &Health) -> Result<()> {
        let key = format!("change:{}", pool.name);
        let stopped = h.change.as_ref().is_some_and(|c| !c.error.is_empty());
        if !stopped {
            let _ = self.store.resolve(&key);
        }
        if h.state != State::Changing {
            return Ok(());
        }
        if stopped {
            let params = [("pool", pool.label())];
            let notice = Notice::new(key, "pool_change", WARNING, &params);
            return self.store.raise(notice);
        }
        if let Err(e) = resume_change(self.ctx, pool) {
            let fields = [("pool", pool.name.as_str().into()), log::err(&e)];
            log::error("change of a pool", &fields);
        }
        Ok(())
    }

    /// Keeps room for replacing a disk (BUG-420), and tells the person before a
    /// disk dies when the pool is too full for it.
    fn reserve(&self, pool: &Pool) -> Result<()> {
        if !self.hourly("reserve", &pool.name) {
            return Ok(());
        }
        let key = format!("reserve:{}", pool.name);
        match reserve(self.ctx, pool) {
            Ok(()) => {
                let _ = self.store.resolve(&key);
            }
            Err(e) if e.kind == Kind::NoReserve => {
                let params = [("pool", pool.label())];
                let notice = Notice::new(key, "no_reserve", WARNING, &params);
                return self.store.raise(notice);
            }
            Err(e) => {
                let fields = [("pool", pool.name.as_str().into()), log::err(&e)];
                log::error("room for a replacement", &fields);
            }
        }
        Ok(())
    }

    /// Starts the second copy (BUG-396), at most once an hour: when it fails,
    /// say on a full pool, it fails again at once.
    fn mirror(&self, pool: &Pool) {
        if !self.hourly("mirror", &pool.name) {
            return;
        }
        let name = ("pool", pool.name.as_str().into());
        match mirror(self.ctx, pool) {
            Ok(()) => log::info(
                "part of the pool lies on one disk only, making the second copy",
                &[name],
            ),
            Err(e) => log::error("second copy", &[name, log::err(&e)]),
        }
    }

    /// True once an hour for a pool and what is done with it.
    fn hourly(&self, what: &str, pool: &str) -> bool {
        let stamp = format!("{}/kinolune-{what}-{pool}", self.stamps);
        let age = fs::metadata(&stamp)
            .and_then(|m| m.modified())
            .map(|t| SystemTime::now().duration_since(t).unwrap_or_default());
        if age.is_ok_and(|a| a < Duration::from_secs(3600)) {
            return false;
        }
        let _ = fs::remove_file(&stamp);
        let _ = files::write(&stamp, b"", 0o600);
        true
    }

    /// Notices media archives that lost a disk or are not protected, and goes
    /// on with bringing files back after a restart (DIST-023).
    fn archives(&self) -> Result<()> {
        let mut errs = Errors::default();
        for a in self.archives.list() {
            let s = self.archives.status(self.ctx.run, &a);
            let last = &s.last;
            if !s.is_broken() && !last.restore.is_empty() && last.error.is_empty() && !s.job {
                errs.add(archive::restore(self.ctx.run, &a));
                continue;
            }
            let failed = s.state == archive::State::Failed && !last.error.is_empty();
            for (code, level, on, param) in [
                ("archive_degraded", CRITICAL, s.is_broken(), None),
                (
                    "archive_held",
                    WARNING,
                    last.held > 0,
                    Some(("files", last.held.to_string())),
                ),
                (
                    "archive_failed",
                    WARNING,
                    failed,
                    Some(("error", last.error.clone())),
                ),
                (
                    "archive_lost",
                    WARNING,
                    last.lost > 0,
                    Some(("files", last.lost.to_string())),
                ),
            ] {
                let key = format!("{code}:{}", a.name);
                if !on {
                    let _ = self.store.resolve(&key);
                    continue;
                }
                let mut params = vec![("pool", a.label())];
                params.extend(param.as_ref().map(|(k, v)| (*k, v.as_str())));
                errs.add(self.store.raise(Notice::new(key, code, level, &params)));
            }
        }
        errs.done()
    }

    /// The pools in which a disk is filled, both copies are compared or a
    /// change is under way, and archives whose files come back.
    pub fn busy(&self) -> Vec<String> {
        let mut out = Vec::new();
        for pool in self.ctx.paths.list() {
            let h = status(self.ctx, &pool);
            let waits = h.change.as_ref().is_some_and(|c| !c.error.is_empty());
            if matches!(h.state, State::Rebuilding | State::Checking)
                || h.state == State::Changing && !waits
            {
                out.push(format!("pool {}: {}", pool.label(), h.state));
            }
        }
        for a in self.archives.list() {
            // Protecting new files goes on by itself after a restart.
            let s = self.archives.status(self.ctx.run, &a);
            if s.job && !s.last.restore.is_empty() {
                out.push(format!("archive {}: {}", a.label(), s.state));
            }
        }
        out
    }
}
