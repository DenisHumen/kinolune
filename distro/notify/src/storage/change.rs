// SPDX-License-Identifier: MPL-2.0

//! A change of the disks or the protection of a pool that is under way
//! (DIST-046). `alpha-admin` plans and does it; here it is only found, and
//! goes on after a restart.

use serde::Deserialize;

use super::{Ctx, Paths, Pool};
use crate::{error::Result, files, json};

/// What `<checks>/<uuid>.change` says; the rest of it is for the job.
#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Change {
    /// Why it stopped; it waits for a person then.
    pub error: String,
}

impl Change {
    pub fn load(p: &Paths, pool: &Pool) -> Option<Self> {
        if pool.uuid.is_empty() {
            return None;
        }
        let data = files::text(&format!("{}/{}.change", p.checks, pool.uuid))?;
        json::parse(data.as_bytes()).ok()
    }
}

pub fn unit(pool: &str) -> String {
    format!("kinolune-change-{pool}.service")
}

/// Starts the job of a noted change, unless it runs or waits for a person.
pub fn resume_change(ctx: Ctx, pool: &Pool) -> Result<()> {
    if Change::load(ctx.paths, pool).is_none_or(|c| !c.error.is_empty()) {
        return Ok(());
    }
    let (name, unit) = (&pool.name, unit(&pool.name));
    if ctx
        .run
        .run("systemctl", &["is-active", "--quiet", &unit])
        .err
        .is_none()
    {
        return Ok(());
    }
    ctx.run.run("systemctl", &["reset-failed", &unit]);
    let args = [
        &format!("--unit={unit}"),
        "--collect",
        "--service-type=exec",
        "--property=Nice=10",
        "--property=IOSchedulingClass=best-effort",
        "--property=IOSchedulingPriority=7",
        &format!("--description=Kinolune OS: the pool {name} is being changed"),
        "/usr/libexec/alpha/alpha-admin-priv",
        "change-pool",
        name,
    ];
    ctx.run
        .run("systemd-run", &args)
        .or_said(format!("the change of pool {name} was not started"))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::fs;

    use super::{super::tests::paths, *};
    use crate::run::tests::Fake;

    #[test]
    fn note() {
        let (_dir, p) = paths();
        p.add_pool("media", "1111-2222", "btrfs raid1/raid1", "");
        let pool = p.info("media");
        let run = Fake::default();
        let ctx = Ctx {
            run: &run,
            paths: &p,
        };
        run.fail("systemctl is-active");
        assert!(Change::load(&p, &pool).is_none() && Change::load(&p, &Pool::default()).is_none());
        resume_change(ctx, &pool).unwrap();
        assert!(run.ran.borrow().is_empty());

        let note = format!("{}/1111-2222.change", p.checks);
        let go = r#"{"goal":"mirror","from":"btrfs raid1/raid1","to":"btrfs raid1/raid1","remove":[1],"started":"2027-01-01T10:00:00Z","phase":"remove"}"#;
        fs::write(&note, go).unwrap();
        assert_eq!(Change::load(&p, &pool), Some(Change::default()));
        resume_change(ctx, &pool).unwrap();
        assert_eq!(
            run.count("systemd-run --unit=kinolune-change-media.service"),
            1
        );
        assert_eq!(run.count("alpha-admin-priv change-pool media"), 1);

        // It waits for a person.
        fs::write(&note, r#"{"phase":"remove","error":"no_room"}"#).unwrap();
        resume_change(ctx, &pool).unwrap();
        assert_eq!(run.count("systemd-run"), 1);
        // A file that a power cut has torn is no change.
        fs::write(&note, r#"{"goal":"#).unwrap();
        assert!(Change::load(&p, &pool).is_none());
    }
}
