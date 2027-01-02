// SPDX-License-Identifier: MPL-2.0

//! `alpha-notify` records the notices of Kinolune OS (DIST-016) and runs the
//! maintenance checks that make them:
//!
//! ```text
//! alpha-notify mdadm EVENT ARRAY [DISK]  mdadm --monitor's PROGRAM (/etc/mdadm.conf)
//! alpha-notify smartd                    smartd's -M exec (SMARTD_* environment)
//! alpha-notify collect                   alpha-notify.service: records what the two
//!                                        above sent to the journal
//! alpha-notify space                     /var and every pool against 85 % and 95 %
//!                                        (alpha-space-check.timer, hourly)
//! alpha-notify scrub                     btrfs scrub of every pool, errors noticed
//!                                        (alpha-scrub.timer, monthly)
//! alpha-notify busy                      what must not be cut off: work on the pools,
//!                                        backups, restores; no automatic restart
//!                                        meanwhile (BUG-397, BUG-877)
//! alpha-notify mounts                    pools stay mounted when a disk dies (BUG-398)
//! alpha-notify health                    the same, and pools without their full set of
//!                                        disks (alpha-pool-health.timer, every 5 minutes;
//!                                        btrfs pools: mdadm --monitor tells about arrays)
//! alpha-notify test mail|ntfy            sends a test notice as the settings in the
//!                                        standard input say, and answers why not: the
//!                                        page asks (DIST-081)
//! alpha-notify started | stopped         how the computer went down the last time
//!                                        (kinolune-last-stop.service, BUG-852)
//! alpha-notify send                      what is new goes out by mail and ntfy, as
//!                                        /etc/alpha/notify.json says (kinolune-notify.path
//!                                        and .timer, DIST-073)
//! ```
//!
//! mdadm and smartd run their programs in their own SELinux domains, which may
//! log but not write under /var/lib: there the event goes to the journal
//! (identifier `alpha-notify-event`, JSON), and `collect` records it.
//!
//! The admin page lists the notices (/var/lib/alpha/notify).

mod archive;
mod checks;
mod error;
mod files;
mod journal;
mod json;
mod log;
mod notify;
mod run;
mod scrub;
mod spare;
mod storage;
mod sys;
mod tasks;
mod time;

use std::{
    env,
    io::{self, Read},
    process::exit,
    thread,
    time::Duration,
};

use crate::{
    checks::Checks,
    error::{Error, Errors, Result},
    notify::{Sender, Stops, Store},
    run::System,
    storage::{Ctx, keep_mounted},
    time::Time,
};

/// Nothing here takes so long. What does hangs, and the next start of the
/// timer waits for it.
const LIMIT: Duration = Duration::from_secs(12 * 3600);

fn main() {
    let args: Vec<_> = env::args_os()
        .map(|a| a.to_string_lossy().into_owned())
        .collect();
    let Some(cmd) = args.get(1) else {
        eprintln!("usage: alpha-notify mdadm|smartd|space|scrub|started|stopped …");
        exit(2);
    };
    let code = match run(cmd, &args[2..]) {
        Ok(()) => 0,
        Err(e) => failed(cmd, &e),
    };
    exit(code);
}

fn failed(cmd: &str, e: &Error) -> i32 {
    log::error("alpha-notify", &[("cmd", cmd.into()), log::err(e)]);
    1
}

fn sender(store: &Store) -> Sender<'_> {
    let host = files::text("/proc/sys/kernel/hostname").unwrap_or_default();
    Sender::new(store, notify::language(), host.trim().into())
}

fn run(cmd: &str, args: &[String]) -> Result<()> {
    // `collect` is a service, and a scrub must be stopped in the kernel.
    if !matches!(cmd, "collect" | "scrub") {
        let cmd = cmd.to_string();
        thread::spawn(move || {
            thread::sleep(LIMIT);
            exit(failed(&cmd, &Error::new("context deadline exceeded")));
        });
    }
    let store = Store::new(notify::DIR);
    let paths = storage::Paths::default();
    let ctx = Ctx {
        run: &System,
        paths: &paths,
    };
    let checks = Checks::new(ctx, &store);
    let stops = Stops {
        root: String::new(),
        dir: notify::DIR.into(),
    };
    match cmd {
        "mdadm" => {
            let arg = |i: usize| args.get(i).map_or("", String::as_str);
            journal::emit(&notify::from_mdadm(arg(0), arg(1), arg(2)))
        }
        "smartd" => journal::emit(&notify::from_smartd(|k| {
            let value = env::var_os(k).unwrap_or_default();
            value.to_string_lossy().into_owned()
        })),
        "collect" => journal::collect(&store),
        "space" => checks.space(),
        "scrub" => scrub::run(ctx, &store, LIMIT),
        "health" => {
            if let Err(e) = keep_mounted(ctx, false) {
                log::error("mounts of the pools", &[log::err(&e)]);
            }
            checks.health()
        }
        "send" => sender(&store).send(Time::now()),
        "test" => {
            let mut settings = Vec::new();
            io::stdin().read_to_end(&mut settings)?;
            let by = args.first().map_or("", String::as_str);
            let (reason, why) = match sender(&store).test(by, &settings)? {
                None => ("", String::new()),
                Some(e) => (e.reason(), e.to_string()),
            };
            println!("{reason}\n{why}");
            Ok(())
        }
        "started" => {
            let (notice, saved) = stops.started();
            let mut errs = Errors::default();
            errs.add(saved);
            if let Some(n) = notice {
                errs.add(store.raise(n));
            }
            errs.done()
        }
        "stopped" => stops.stopped(),
        "busy" => checks.busy(&mut io::stdout(), sys::uptime()),
        "mounts" => keep_mounted(ctx, true),
        _ => Err(Error::new(format!("unknown command {cmd:?}"))),
    }
}
